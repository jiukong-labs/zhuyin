import Foundation

/// The virtual key codes 0–127 held at one instant, modifiers excluded.
struct HeldKeySet: Equatable {
    var low: UInt64 = 0
    var high: UInt64 = 0

    static let empty = HeldKeySet()

    var isEmpty: Bool {
        low == 0 && high == 0
    }

    mutating func insert(_ keyCode: Int) {
        guard (0..<128).contains(keyCode) else {
            return
        }
        if keyCode < 64 {
            low |= 1 << UInt64(keyCode)
        } else {
            high |= 1 << UInt64(keyCode - 64)
        }
    }

    /// How many keys are held here that were not held in `earlier`.
    func newlyHeld(since earlier: HeldKeySet) -> UInt32 {
        UInt32((low & ~earlier.low).nonzeroBitCount
            + (high & ~earlier.high).nonzeroBitCount)
    }
}

/// One reading of the session's instantaneous input state.
struct PhysicalInputReading: Equatable {
    /// When the reading was taken, on the `NSEvent.timestamp` clock.
    var time: TimeInterval
    /// The session's modifier flags, including the device-dependent bits
    /// that tell the left and right keys apart.
    var modifierFlags: UInt64
    /// Keys other than modifiers.
    var keysDown: HeldKeySet
    /// One bit per mouse button.
    var mouseButtonsDown: UInt32
}

/// Counts physical key, button and modifier presses from successive readings
/// of the session's instantaneous input state.
///
/// From macOS 27.2, WindowServer's per-type event counters and last-event
/// times only advance on half-second boundaries, and the times are rounded
/// down to them: on 2026-12-08 a Shift tap's release read back as the
/// previous tap's time, and a standalone tap usually showed no modifier event
/// at all by the time polling saw Shift come up. The instantaneous modifier,
/// key and button states still change as keys move, measured within 2 ms of
/// the timestamps clients deliver. Counting changes between those states
/// restores the counts and times the polling fallback and the event path
/// judge Shift gestures by.
///
/// A key pressed and released entirely between two readings is not counted;
/// polling every 15 ms is shorter than a deliberate keystroke.
struct PhysicalInputTracker {
    /// Bits that each follow one physical modifier key: the device-dependent
    /// left and right Control, Shift, Command and Option bits, and Caps Lock.
    /// The device-independent bits are left out, so one key's edge counts
    /// once. So is Fn, which macOS also reports for arrow and function keys;
    /// Fn held with Shift still interrupts a tap as another modifier.
    static let modifierKeyBits: UInt64 = 0x0000_207F | 0x0001_0000

    /// Device-dependent left and right Shift bits.
    static let leftShiftBit: UInt64 = 0x0000_0002
    static let rightShiftBit: UInt64 = 0x0000_0004
    /// The device-independent Shift bit.
    static let shiftBit: UInt64 = 0x0002_0000
    /// Command, Control, Option and Fn, device-independent.
    static let otherModifierBits: UInt64 = 0x0010_0000 | 0x0004_0000 | 0x0008_0000 | 0x0080_0000
    /// Command and Control, device-independent.
    static let commandOrControlBits: UInt64 = 0x0010_0000 | 0x0004_0000

    private var previous: PhysicalInputReading?
    private(set) var modifierTransitions: UInt32 = 0
    private(set) var keyPresses: UInt32 = 0
    private(set) var mousePresses: UInt32 = 0
    /// The latest reading before the newest modifier change was seen: the
    /// change happened after this time and no later than the next reading.
    private(set) var lastModifierChangeTime: TimeInterval = 0
    /// How long the interval holding that change was.
    private(set) var lastModifierChangeWindow: TimeInterval = 0
    /// The latest reading before the newest key press was seen.
    private(set) var lastKeyPressTime: TimeInterval?

    /// Forget the previous reading, so a gap in polling is not read as one
    /// long interval. Counts keep increasing across the gap.
    mutating func reset() {
        previous = nil
    }

    mutating func ingest(_ reading: PhysicalInputReading) -> SystemKeyboardSample {
        defer { previous = reading }

        if let previous {
            let changedModifiers = (reading.modifierFlags ^ previous.modifierFlags)
                & Self.modifierKeyBits
            if changedModifiers != 0 {
                modifierTransitions &+= UInt32(changedModifiers.nonzeroBitCount)
                lastModifierChangeTime = previous.time
                lastModifierChangeWindow = reading.time - previous.time
            }
            let newKeys = reading.keysDown.newlyHeld(since: previous.keysDown)
            if newKeys > 0 {
                keyPresses &+= newKeys
                lastKeyPressTime = previous.time
            }
            mousePresses &+= UInt32(
                (reading.mouseButtonsDown & ~previous.mouseButtonsDown).nonzeroBitCount
            )
        }

        return SystemKeyboardSample(
            lastModifierChangeTime: lastModifierChangeTime,
            lastModifierChangeWindow: lastModifierChangeWindow,
            leftShiftDown: reading.modifierFlags & Self.leftShiftBit != 0,
            rightShiftDown: reading.modifierFlags & Self.rightShiftBit != 0,
            otherModifierDown: reading.modifierFlags & Self.otherModifierBits != 0,
            keyDownCount: keyPresses,
            mouseDownCount: mousePresses,
            flagsChangedCount: modifierTransitions
        )
    }
}
