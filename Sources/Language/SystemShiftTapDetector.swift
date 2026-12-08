import Foundation

/// One reading of the session's keyboard state, taken by polling instead of
/// from events a client decided to forward.
///
/// Some observed client sessions deliver ordinary key-downs while omitting
/// Shift `flagsChanged` events. The session's instantaneous state provides an
/// independent observation of the gesture without assuming which layer lost
/// it. `PhysicalInputTracker` derives the counts and times from successive
/// readings of that state.
struct SystemKeyboardSample: Equatable {
    /// The latest moment the most recent modifier change is known not to
    /// have happened yet, in seconds since system startup, the clock
    /// `NSEvent.timestamp` uses. The change happened within
    /// `lastModifierChangeWindow` after it.
    var lastModifierChangeTime: TimeInterval
    /// How long the interval holding that modifier change was.
    var lastModifierChangeWindow: TimeInterval = 0
    /// Side-specific Shift state. A Shift reported without a side counts as
    /// neither, so it can never produce a tap for the wrong side.
    var leftShiftDown: Bool
    var rightShiftDown: Bool
    /// Command, Control, Option or Function held at this instant.
    var otherModifierDown: Bool
    /// Presses counted since polling began. A press between two samples still
    /// shows up, as long as the key was still held at the later one.
    var keyDownCount: UInt32
    var mouseDownCount: UInt32
    var flagsChangedCount: UInt32
}

/// A standalone Shift tap recovered from keyboard state.
struct SystemShiftTap: Equatable {
    var side: ShiftKeySide
    /// When this Shift key was pressed, on the `NSEvent.timestamp` clock.
    var pressTime: TimeInterval
    /// When the Shift key was released, on the `NSEvent.timestamp` clock.
    var releaseTime: TimeInterval
    /// The modifier-change count at this physical release. Unlike a forwarded
    /// event's timestamp, this identifies the sampled release even when a
    /// client delivers both edges after the key is up.
    var releaseCounter: UInt32? = nil
}

/// Why a Shift release seen by polling did not count as a standalone tap.
enum SystemShiftTapRejection: Equatable {
    /// Polling started while Shift was already held.
    case pressNotObserved
    /// Both Shift keys, a change of side, or another modifier during the hold.
    case interrupted
    case keyDown(count: UInt32)
    case mouseDown(count: UInt32)
    /// Modifier events other than exactly this press and release.
    case modifierEvents(count: UInt32)
    /// Polling stalled around the press or release, so its time is too
    /// uncertain to pair with the client's event for the same tap.
    case imprecise(window: TimeInterval)
}

/// Recognizes standalone Shift taps from successive keyboard-state samples.
///
/// A tap qualifies only when exactly one Shift key went down and came back up
/// with nothing else in between: no key-down, no mouse click, no other
/// modifier, and no modifier change beyond that Shift press and release.
struct SystemShiftTapDetector {
    /// The longest interval an edge may have been seen in. A client's event
    /// for the same tap must fall within `ShiftToggleArbiter`'s windows of
    /// the sampled time, or one tap would switch twice.
    static let maximumEdgeWindow: TimeInterval = 0.045

    private struct Baseline {
        var pressTime: TimeInterval
        var pressWindow: TimeInterval
        var keyDownCount: UInt32
        var mouseDownCount: UInt32
        var flagsChangedCount: UInt32
    }

    private var previous: SystemKeyboardSample?
    private var candidate: ShiftKeySide?
    private var isInterrupted = false
    private var baseline: Baseline?
    /// Set by `ingest` when the sample ends a Shift gesture without a tap.
    private(set) var lastRejection: SystemShiftTapRejection?

    mutating func reset() {
        previous = nil
        clearGesture()
    }

    /// Feeds the next sample and returns a tap when this sample completes one.
    mutating func ingest(_ sample: SystemKeyboardSample) -> SystemShiftTap? {
        defer { previous = sample }
        lastRejection = nil

        let isShiftDown = sample.leftShiftDown || sample.rightShiftDown
        guard let previous else {
            // Polling can start while Shift is already held. That press was
            // never observed, so its release must not count as a tap.
            if isShiftDown {
                candidate = nil
                isInterrupted = true
            }
            return nil
        }

        let wasShiftDown = previous.leftShiftDown || previous.rightShiftDown

        switch (wasShiftDown, isShiftDown) {
        case (false, true):
            beginGesture(with: sample, after: previous)
            return nil
        case (true, true):
            continueGesture(with: sample, after: previous)
            return nil
        case (true, false):
            defer { clearGesture() }
            return completedTap(at: sample)
        case (false, false):
            return nil
        }
    }

    private mutating func beginGesture(
        with sample: SystemKeyboardSample,
        after previous: SystemKeyboardSample
    ) {
        // Measure from the last sample with Shift up. A key typed within the
        // same polling interval as the Shift press then counts against the
        // tap, which errs toward not switching over switching mid-word.
        baseline = Baseline(
            pressTime: sample.lastModifierChangeTime,
            pressWindow: sample.lastModifierChangeWindow,
            keyDownCount: previous.keyDownCount,
            mouseDownCount: previous.mouseDownCount,
            flagsChangedCount: previous.flagsChangedCount
        )

        if sample.leftShiftDown && sample.rightShiftDown {
            candidate = nil
            isInterrupted = true
            return
        }

        candidate = sample.leftShiftDown ? .left : .right
        isInterrupted = sample.otherModifierDown
    }

    private mutating func continueGesture(
        with sample: SystemKeyboardSample,
        after previous: SystemKeyboardSample
    ) {
        if sample.otherModifierDown
            || (sample.leftShiftDown && sample.rightShiftDown)
            || sample.leftShiftDown != previous.leftShiftDown
            || sample.rightShiftDown != previous.rightShiftDown {
            isInterrupted = true
        }
    }

    private mutating func completedTap(at sample: SystemKeyboardSample) -> SystemShiftTap? {
        guard let baseline else {
            lastRejection = .pressNotObserved
            return nil
        }
        guard let candidate,
              !isInterrupted,
              !sample.otherModifierDown else {
            lastRejection = .interrupted
            return nil
        }

        // Exactly the Shift press and its release may have changed modifiers.
        let expectedFlagsChanged: UInt32 = 2
        let keyDowns = sample.keyDownCount &- baseline.keyDownCount
        let mouseDowns = sample.mouseDownCount &- baseline.mouseDownCount
        let modifierEvents = sample.flagsChangedCount &- baseline.flagsChangedCount
        guard keyDowns == 0 else {
            lastRejection = .keyDown(count: keyDowns)
            return nil
        }
        guard mouseDowns == 0 else {
            lastRejection = .mouseDown(count: mouseDowns)
            return nil
        }
        guard modifierEvents == expectedFlagsChanged else {
            lastRejection = .modifierEvents(count: modifierEvents)
            return nil
        }
        let window = max(baseline.pressWindow, sample.lastModifierChangeWindow)
        guard window <= Self.maximumEdgeWindow else {
            lastRejection = .imprecise(window: window)
            return nil
        }

        // With no other modifier change since the press, the latest one is
        // this Shift release.
        return SystemShiftTap(
            side: candidate,
            pressTime: baseline.pressTime,
            releaseTime: sample.lastModifierChangeTime,
            releaseCounter: sample.flagsChangedCount
        )
    }

    private mutating func clearGesture() {
        candidate = nil
        isInterrupted = false
        baseline = nil
    }
}
