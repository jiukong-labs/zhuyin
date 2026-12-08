import XCTest

final class PhysicalInputTrackerTests: XCTestCase {
    private let leftShift = PhysicalInputTracker.leftShiftBit | PhysicalInputTracker.shiftBit
    private let rightShift = PhysicalInputTracker.rightShiftBit | PhysicalInputTracker.shiftBit
    /// Left Command: its device-dependent bit and the device-independent one.
    private let leftCommand: UInt64 = 0x0000_0008 | 0x0010_0000
    private let keyA = 0x00
    private let keyNine = 0x19

    func testShiftPressAndReleaseCountOneModifierChangeEach() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()

        _ = tracker.ingest(input.next())
        let pressed = tracker.ingest(input.next(flags: leftShift))
        XCTAssertEqual(pressed.flagsChangedCount, 1)
        XCTAssertTrue(pressed.leftShiftDown)
        XCTAssertFalse(pressed.rightShiftDown)
        let released = tracker.ingest(input.next())
        XCTAssertEqual(released.flagsChangedCount, 2)
        XCTAssertEqual(released.keyDownCount, 0)
    }

    func testChangeTimeIsTheLastReadingBeforeTheChangeWasSeen() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()

        let before = input.next()
        _ = tracker.ingest(before)
        let pressed = tracker.ingest(input.next(flags: rightShift))
        XCTAssertEqual(pressed.lastModifierChangeTime, before.time)
        XCTAssertEqual(pressed.lastModifierChangeWindow, input.interval, accuracy: 1e-9)
        XCTAssertTrue(pressed.rightShiftDown)
    }

    func testHeldKeyCountsOncePerPress() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()

        _ = tracker.ingest(input.next())
        _ = tracker.ingest(input.next(keys: [keyA]))
        _ = tracker.ingest(input.next(keys: [keyA]))
        let second = tracker.ingest(input.next(keys: [keyA, keyNine]))
        XCTAssertEqual(second.keyDownCount, 2)
        _ = tracker.ingest(input.next())
        let beforeLastPress = input.time
        let again = tracker.ingest(input.next(keys: [keyA]))
        XCTAssertEqual(again.keyDownCount, 3)
        XCTAssertEqual(tracker.lastKeyPressTime, beforeLastPress)
    }

    func testMouseButtonPressIsCounted() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()

        _ = tracker.ingest(input.next())
        let clicked = tracker.ingest(input.next(buttons: 0b1))
        XCTAssertEqual(clicked.mouseDownCount, 1)
        XCTAssertEqual(clicked.keyDownCount, 0)
    }

    func testCommandCountsAsOneChangeAndAsAnotherModifier() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()

        _ = tracker.ingest(input.next())
        let pressed = tracker.ingest(input.next(flags: leftCommand))
        XCTAssertEqual(pressed.flagsChangedCount, 1)
        XCTAssertTrue(pressed.otherModifierDown)
    }

    func testFirstReadingCountsNothing() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()

        let first = tracker.ingest(input.next(flags: leftShift, keys: [keyA]))
        XCTAssertEqual(first.flagsChangedCount, 0)
        XCTAssertEqual(first.keyDownCount, 0)
    }

    func testResetDoesNotCountAcrossAPollingGap() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()

        _ = tracker.ingest(input.next())
        tracker.reset()
        let resumed = tracker.ingest(input.next(flags: leftShift))
        XCTAssertEqual(resumed.flagsChangedCount, 0)
    }

    func testKeyCodesOutsideTheRangeAreIgnored() {
        var keys = HeldKeySet.empty
        keys.insert(0x7F)
        keys.insert(0x80)
        keys.insert(-1)
        XCTAssertEqual(keys.newlyHeld(since: .empty), 1)
    }

    // MARK: With the Shift tap detector

    func testStandaloneTapIsRecognized() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()
        var detector = SystemShiftTapDetector()

        XCTAssertNil(detector.ingest(tracker.ingest(input.next())))
        let beforePress = input.time
        XCTAssertNil(detector.ingest(tracker.ingest(input.next(flags: rightShift))))
        XCTAssertNil(detector.ingest(tracker.ingest(input.next(flags: rightShift))))
        let beforeRelease = input.time
        let tap = detector.ingest(tracker.ingest(input.next()))
        XCTAssertEqual(
            tap,
            SystemShiftTap(
                side: .right,
                pressTime: beforePress,
                releaseTime: beforeRelease,
                releaseCounter: 2
            )
        )
    }

    func testKeyTypedWhileShiftIsHeldIsAChord() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()
        var detector = SystemShiftTapDetector()

        _ = detector.ingest(tracker.ingest(input.next()))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift)))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift, keys: [keyNine])))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift)))
        XCTAssertNil(detector.ingest(tracker.ingest(input.next())))
        XCTAssertEqual(detector.lastRejection, .keyDown(count: 1))
    }

    func testKeyStillHeldAtTheReleaseIsAChord() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()
        var detector = SystemShiftTapDetector()

        _ = detector.ingest(tracker.ingest(input.next()))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift)))
        // The key went down in the same interval as the Shift release.
        XCTAssertNil(detector.ingest(tracker.ingest(input.next(keys: [keyNine]))))
        XCTAssertEqual(detector.lastRejection, .keyDown(count: 1))
    }

    func testKeyTypedJustBeforeThePressIsAChord() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()
        var detector = SystemShiftTapDetector()

        _ = detector.ingest(tracker.ingest(input.next()))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift, keys: [keyA])))
        XCTAssertNil(detector.ingest(tracker.ingest(input.next())))
    }

    func testKeyHeldFromBeforeTheTapDoesNotCount() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()
        var detector = SystemShiftTapDetector()

        _ = detector.ingest(tracker.ingest(input.next(keys: [keyA])))
        _ = detector.ingest(tracker.ingest(input.next(keys: [keyA])))
        _ = detector.ingest(tracker.ingest(input.next()))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift)))
        XCTAssertNotNil(detector.ingest(tracker.ingest(input.next())))
    }

    func testClickWhileShiftIsHeldIsAChord() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()
        var detector = SystemShiftTapDetector()

        _ = detector.ingest(tracker.ingest(input.next()))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift)))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift, buttons: 0b1)))
        XCTAssertNil(detector.ingest(tracker.ingest(input.next())))
        XCTAssertEqual(detector.lastRejection, .mouseDown(count: 1))
    }

    func testStalledPollingAroundTheReleaseIsTooImprecise() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()
        var detector = SystemShiftTapDetector()

        _ = detector.ingest(tracker.ingest(input.next()))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift)))
        input.time += 0.1
        XCTAssertNil(detector.ingest(tracker.ingest(input.next())))
        guard case .imprecise = detector.lastRejection else {
            return XCTFail("expected an imprecise rejection, got \(String(describing: detector.lastRejection))")
        }
    }

    func testOnDemandReadingBetweenPollsShortensTheWindow() {
        var input = InputTimeline()
        var tracker = PhysicalInputTracker()
        var detector = SystemShiftTapDetector()

        _ = detector.ingest(tracker.ingest(input.next()))
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift)))
        // The event path read the state just before the release.
        input.interval = 0.004
        _ = detector.ingest(tracker.ingest(input.next(flags: leftShift)))
        let beforeRelease = input.time
        input.interval = 0.011
        let tap = detector.ingest(tracker.ingest(input.next()))
        XCTAssertEqual(tap?.releaseTime, beforeRelease)
    }
}

/// Readings 15 ms apart, as the fallback polls.
private struct InputTimeline {
    var time: TimeInterval = 100
    var interval: TimeInterval = 0.015

    mutating func next(
        flags: UInt64 = 0,
        keys: [Int] = [],
        buttons: UInt32 = 0
    ) -> PhysicalInputReading {
        time += interval
        var held = HeldKeySet.empty
        for key in keys {
            held.insert(key)
        }
        return PhysicalInputReading(
            time: time,
            modifierFlags: flags,
            keysDown: held,
            mouseButtonsDown: buttons
        )
    }
}
