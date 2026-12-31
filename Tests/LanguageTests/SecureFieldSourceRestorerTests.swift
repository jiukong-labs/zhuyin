import XCTest

final class SecureFieldSourceRestorerTests: XCTestCase {
    private typealias SecureInput = SecureFieldSourceRestorer.SecureInput

    private let abc = "com.apple.keylayout.ABC"
    private let jiukongEnglish = "jiukong.English"
    private let delay = SecureFieldSourceRestorer.restoreDelay

    private let chrome: pid_t = 101
    private let vscode: pid_t = 202
    private let terminal: pid_t = 303
    private let loginwindow: pid_t = 404

    private let off = SecureInput.off

    private func held(by holder: pid_t?, front: pid_t?) -> SecureInput {
        SecureInput(enabled: true, holderPID: holder, frontmostPID: front)
    }

    private var chromeField: SecureInput {
        held(by: chrome, front: chrome)
    }

    private func displacedByPasswordField(
        from mode: LanguageMode = .chinese
    ) -> SecureFieldSourceRestorer {
        var restorer = SecureFieldSourceRestorer(selectedMode: mode)
        restorer.noteJiukongTyping(off)
        XCTAssertEqual(
            restorer.sourceChanged(to: nil, sourceID: abc, secureInput: chromeField, at: 100),
            .preferEnglish
        )
        XCTAssertTrue(restorer.isWaiting)
        return restorer
    }

    private func displacedIntoJiukongEnglish(
        from mode: LanguageMode = .chinese
    ) -> SecureFieldSourceRestorer {
        var restorer = displacedByPasswordField(from: mode)
        restorer.noteEnglishSelectionContext("password")
        XCTAssertEqual(
            restorer.sourceChanged(
                to: .english,
                sourceID: jiukongEnglish,
                secureInput: chromeField,
                at: 100.1
            ),
            .none
        )
        XCTAssertTrue(restorer.isWaiting)
        return restorer
    }

    func testPasswordFieldEndingRestoresJiukong() {
        var restorer = displacedIntoJiukongEnglish()

        XCTAssertEqual(restorer.poll(secureInput: chromeField, currentSourceID: jiukongEnglish, at: 110), .none)
        XCTAssertEqual(restorer.poll(secureInput: off, currentSourceID: jiukongEnglish, at: 124), .none)
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: jiukongEnglish, at: 124 + delay - 0.01),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: jiukongEnglish, at: 124 + delay + 0.01),
            .restore(.chinese)
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testLeavingThePasswordFieldsAppRestoresWhileItKeepsSecureInput() {
        // Chrome kept secure input on after the user moved to VS Code. Keep
        // watching while Jiukong English stands in, then restore the original
        // mode once Chrome is no longer in front.
        var restorer = displacedIntoJiukongEnglish()
        let inVSCode = held(by: chrome, front: vscode)

        XCTAssertEqual(restorer.poll(secureInput: chromeField, currentSourceID: jiukongEnglish, at: 105), .none)
        XCTAssertEqual(restorer.poll(secureInput: inVSCode, currentSourceID: jiukongEnglish, at: 106), .none)
        XCTAssertEqual(
            restorer.poll(secureInput: inVSCode, currentSourceID: jiukongEnglish, at: 106 + delay - 0.01),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: inVSCode, currentSourceID: jiukongEnglish, at: 106 + delay + 0.01),
            .restore(.chinese)
        )
    }

    func testNewTextContextTriesTheOriginalModeAfterJiukongEnglishSettles() {
        var restorer = displacedIntoJiukongEnglish()
        let activationDelay = SecureFieldSourceRestorer.activationRestoreDelay

        XCTAssertEqual(
            restorer.noteJiukongActivated(
                chromeField,
                contextID: "password",
                currentSourceID: jiukongEnglish,
                at: 100.1 + activationDelay - 0.01
            ),
            .none
        )
        XCTAssertEqual(
            restorer.noteJiukongActivated(
                chromeField,
                contextID: "password",
                currentSourceID: jiukongEnglish,
                at: 100.1 + activationDelay + 0.01
            ),
            .none
        )
        XCTAssertEqual(
            restorer.noteJiukongActivated(
                chromeField,
                contextID: "ordinary-text",
                currentSourceID: jiukongEnglish,
                at: 100.1 + activationDelay + 0.01
            ),
            .tryRestore(.chinese)
        )
        XCTAssertTrue(restorer.isWaiting)

        restorer.restoreAttemptSucceeded()
        XCTAssertFalse(restorer.isWaiting)
    }

    func testRefusedContextRestoreKeepsWatchingJiukongEnglish() {
        var restorer = displacedIntoJiukongEnglish()

        XCTAssertEqual(
            restorer.noteJiukongActivated(
                chromeField,
                contextID: "another-password",
                currentSourceID: jiukongEnglish,
                at: 101
            ),
            .tryRestore(.chinese)
        )
        XCTAssertTrue(restorer.isWaiting)
        XCTAssertEqual(
            restorer.poll(secureInput: chromeField, currentSourceID: jiukongEnglish, at: 102),
            .none
        )
    }

    func testReturningToThePasswordFieldsAppBeforeTheDelayKeepsWaiting() {
        var restorer = displacedByPasswordField()

        _ = restorer.poll(secureInput: held(by: chrome, front: vscode), currentSourceID: abc, at: 106)
        XCTAssertEqual(restorer.poll(secureInput: chromeField, currentSourceID: abc, at: 106.1), .none)
        XCTAssertEqual(
            restorer.poll(secureInput: chromeField, currentSourceID: abc, at: 106.1 + delay + 0.01),
            .none
        )
        XCTAssertTrue(restorer.isWaiting)
    }

    func testFieldAppIsTakenOnceTheFrontAppCatchesUp() {
        // Clicking from VS Code straight into a focused Chrome password field
        // can switch the source before the workspace reports Chrome in front.
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(off)
        _ = restorer.sourceChanged(
            to: nil,
            sourceID: abc,
            secureInput: held(by: chrome, front: vscode),
            at: 100
        )

        XCTAssertEqual(
            restorer.poll(secureInput: held(by: chrome, front: vscode), currentSourceID: abc, at: 100 + delay + 0.01),
            .none
        )
        XCTAssertEqual(restorer.poll(secureInput: chromeField, currentSourceID: abc, at: 100.5), .none)
        _ = restorer.poll(secureInput: held(by: chrome, front: vscode), currentSourceID: abc, at: 110)
        XCTAssertEqual(
            restorer.poll(secureInput: held(by: chrome, front: vscode), currentSourceID: abc, at: 110 + delay + 0.01),
            .restore(.chinese)
        )
    }

    func testLockedScreenWaitsForSecureInputToEnd() {
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(off)
        let locked = held(by: loginwindow, front: vscode)
        _ = restorer.sourceChanged(to: nil, sourceID: abc, secureInput: locked, at: 100)

        XCTAssertEqual(restorer.poll(secureInput: locked, currentSourceID: abc, at: 400), .none)
        _ = restorer.poll(secureInput: off, currentSourceID: abc, at: 500)
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: abc, at: 500 + delay + 0.01),
            .restore(.chinese)
        )
    }

    func testLockingTheScreenOverThePasswordFieldKeepsWaiting() {
        var restorer = displacedByPasswordField()

        _ = restorer.poll(secureInput: held(by: loginwindow, front: loginwindow), currentSourceID: abc, at: 110)
        XCTAssertEqual(
            restorer.poll(
                secureInput: held(by: loginwindow, front: loginwindow),
                currentSourceID: abc,
                at: 110 + delay + 0.01
            ),
            .none
        )
        XCTAssertTrue(restorer.isWaiting)
    }

    func testUnknownHolderWaitsForSecureInputToEnd() {
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(off)
        _ = restorer.sourceChanged(
            to: nil,
            sourceID: abc,
            secureInput: held(by: nil, front: chrome),
            at: 100
        )

        XCTAssertEqual(
            restorer.poll(secureInput: held(by: nil, front: vscode), currentSourceID: abc, at: 200),
            .none
        )
        XCTAssertTrue(restorer.isWaiting)
    }

    func testRestoresTheJiukongModeThatWasSelected() {
        var restorer = displacedByPasswordField(from: .english)

        _ = restorer.poll(secureInput: off, currentSourceID: abc, at: 101)
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: abc, at: 101 + delay + 0.01),
            .restore(.english)
        )
    }

    func testMacOSRestoringTheSourceItselfEndsTheWait() {
        var restorer = displacedByPasswordField()

        _ = restorer.poll(secureInput: off, currentSourceID: abc, at: 105)
        XCTAssertEqual(
            restorer.sourceChanged(
                to: .chinese,
                sourceID: "jiukong.Chinese",
                secureInput: off,
                at: 105.1
            ),
            .superseded
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testMovingBetweenPasswordFieldsDoesNotRestoreInBetween() {
        var restorer = displacedByPasswordField()

        _ = restorer.poll(secureInput: off, currentSourceID: abc, at: 105)
        XCTAssertEqual(restorer.poll(secureInput: chromeField, currentSourceID: abc, at: 105.1), .none)
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: abc, at: 105.2),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: abc, at: 105.2 + delay + 0.01),
            .restore(.chinese)
        )
    }

    func testRepeatedNotificationForTheSameSourceKeepsWaiting() {
        var restorer = displacedByPasswordField()

        XCTAssertEqual(
            restorer.sourceChanged(to: nil, sourceID: abc, secureInput: chromeField, at: 100.1),
            .none
        )
        XCTAssertTrue(restorer.isWaiting)
    }

    func testChoosingAnotherSourceWhileWaitingIsLeftAlone() {
        var restorer = displacedByPasswordField()

        XCTAssertEqual(
            restorer.sourceChanged(
                to: nil,
                sourceID: "com.apple.keylayout.US",
                secureInput: off,
                at: 102
            ),
            .superseded
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testSourceChangedWithoutNotificationIsLeftAlone() {
        var restorer = displacedByPasswordField()

        XCTAssertEqual(
            restorer.poll(
                secureInput: off,
                currentSourceID: "com.apple.keylayout.US",
                at: 102
            ),
            .superseded
        )
    }

    func testUserSwitchingToABCOutsideAPasswordFieldIsLeftAlone() {
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(off)
        _ = restorer.sourceChanged(to: nil, sourceID: abc, secureInput: off, at: 100)

        let window = SecureFieldSourceRestorer.confirmationWindow
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: abc, at: 100 + window),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: abc, at: 100 + window + 0.1),
            .dismissed
        )

        // A password field entered later does not turn the choice into one.
        XCTAssertEqual(restorer.poll(secureInput: chromeField, currentSourceID: abc, at: 110), .none)
        XCTAssertEqual(restorer.poll(secureInput: off, currentSourceID: abc, at: 120), .none)
        XCTAssertFalse(restorer.isWaiting)
    }

    func testSecureInputStartingJustAfterTheSwitchCounts() {
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(off)
        _ = restorer.sourceChanged(to: nil, sourceID: abc, secureInput: off, at: 100)

        XCTAssertEqual(
            restorer.poll(secureInput: chromeField, currentSourceID: abc, at: 100.2),
            .preferEnglish
        )
        _ = restorer.poll(secureInput: off, currentSourceID: abc, at: 108)
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: abc, at: 108 + delay + 0.01),
            .restore(.chinese)
        )
    }

    func testSwitchUnderSecureKeyboardEntryIsTheUsers() {
        // Terminal's Secure Keyboard Entry keeps secure input on while typing
        // with Jiukong, so a switch to ABC there is a deliberate choice.
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        let secureKeyboardEntry = held(by: terminal, front: terminal)
        restorer.noteJiukongTyping(secureKeyboardEntry)
        _ = restorer.noteJiukongActivated(
            secureKeyboardEntry,
            contextID: "terminal",
            currentSourceID: "jiukong.Chinese",
            at: 99
        )

        XCTAssertEqual(
            restorer.sourceChanged(to: nil, sourceID: abc, secureInput: secureKeyboardEntry, at: 100),
            .notWatched
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testSecureInputOfUnknownOriginWhileTypingIsTheUsers() {
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(held(by: nil, front: nil))

        XCTAssertEqual(
            restorer.sourceChanged(to: nil, sourceID: abc, secureInput: held(by: nil, front: nil), at: 100),
            .notWatched
        )
    }

    func testPasswordFieldThatActivatesJiukongIsStillWatched() {
        // A Chrome page whose password field already had focus activated
        // Jiukong with secure input already on, just before macOS selected
        // ABC, and Jiukong then took the switch for the user's.
        for front in [chrome, vscode] {
            var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
            restorer.noteJiukongTyping(off)
            _ = restorer.noteJiukongActivated(
                held(by: chrome, front: front),
                contextID: "password",
                currentSourceID: "jiukong.Chinese",
                at: 99
            )

            XCTAssertEqual(
                restorer.sourceChanged(
                    to: nil,
                    sourceID: abc,
                    secureInput: held(by: chrome, front: front),
                    at: 100
                ),
                .preferEnglish
            )
            XCTAssertTrue(restorer.isWaiting)
        }
    }

    func testTypingWhileAnotherAppHoldsSecureInputStillWatchesTheNextPasswordField() {
        // After a restore in VS Code while Chrome still held secure input,
        // returning to Chrome's password field must be watched again.
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(held(by: chrome, front: vscode))

        _ = restorer.sourceChanged(to: nil, sourceID: abc, secureInput: chromeField, at: 100)
        XCTAssertTrue(restorer.isWaiting)
    }

    func testActivationWithoutSecureInputInFrontClearsTheTypingSample() {
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(held(by: terminal, front: terminal))
        _ = restorer.noteJiukongActivated(
            off,
            contextID: "ordinary-text",
            currentSourceID: "jiukong.Chinese",
            at: 99
        )

        _ = restorer.sourceChanged(to: nil, sourceID: abc, secureInput: chromeField, at: 100)
        XCTAssertTrue(restorer.isWaiting)
    }

    func testSwitchFromAnotherSourceIsNotWatched() {
        var restorer = SecureFieldSourceRestorer(selectedMode: nil)
        restorer.noteJiukongTyping(off)

        _ = restorer.sourceChanged(to: nil, sourceID: abc, secureInput: chromeField, at: 100)
        XCTAssertFalse(restorer.isWaiting)
    }

    // MARK: macOS selecting Jiukong English itself

    /// macOS picked the ASCII-capable Jiukong English for a Chrome password
    /// field straight from Chinese, as traced on 2026-12-08.
    private func switchedStraightToJiukongEnglish(
        secureInput: SecureInput? = nil
    ) -> SecureFieldSourceRestorer {
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(off)
        XCTAssertEqual(
            restorer.sourceChanged(
                to: .english,
                sourceID: jiukongEnglish,
                secureInput: secureInput ?? chromeField,
                at: 100,
                contextID: "password"
            ),
            .none
        )
        XCTAssertTrue(restorer.isWaiting)
        return restorer
    }

    func testDirectSwitchToJiukongEnglishRestoresAfterLeavingThePasswordFieldsApp() {
        // Chrome kept secure input on after the user moved to VS Code, which
        // stayed in English until the user pressed Shift.
        var restorer = switchedStraightToJiukongEnglish()
        let inVSCode = held(by: chrome, front: vscode)

        XCTAssertEqual(
            restorer.poll(secureInput: chromeField, currentSourceID: jiukongEnglish, at: 105),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: inVSCode, currentSourceID: jiukongEnglish, at: 106),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: inVSCode, currentSourceID: jiukongEnglish, at: 106 + delay + 0.01),
            .restore(.chinese)
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testDirectSwitchToJiukongEnglishRestoresWhenTheFieldEnds() {
        var restorer = switchedStraightToJiukongEnglish()

        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: jiukongEnglish, at: 110),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: jiukongEnglish, at: 110 + delay + 0.01),
            .restore(.chinese)
        )
    }

    func testDirectSwitchConfirmedJustAfterTheChange() {
        var restorer = switchedStraightToJiukongEnglish(secureInput: off)

        XCTAssertEqual(
            restorer.poll(secureInput: chromeField, currentSourceID: jiukongEnglish, at: 100.2),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: jiukongEnglish, at: 101),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: jiukongEnglish, at: 101 + delay + 0.01),
            .restore(.chinese)
        )
    }

    func testDirectSwitchTriesTheOriginalModeInANewTextContext() {
        var restorer = switchedStraightToJiukongEnglish()

        XCTAssertEqual(
            restorer.noteJiukongActivated(
                chromeField,
                contextID: "password",
                currentSourceID: jiukongEnglish,
                at: 101
            ),
            .none
        )
        XCTAssertEqual(
            restorer.noteJiukongActivated(
                chromeField,
                contextID: "ordinary-text",
                currentSourceID: jiukongEnglish,
                at: 101
            ),
            .tryRestore(.chinese)
        )
    }

    func testChoosingJiukongEnglishOutsideAPasswordFieldIsLeftAlone() {
        var restorer = switchedStraightToJiukongEnglish(secureInput: off)
        let window = SecureFieldSourceRestorer.confirmationWindow

        XCTAssertEqual(
            restorer.noteJiukongActivated(
                off,
                contextID: "ordinary-text",
                currentSourceID: jiukongEnglish,
                at: 100 + window + 0.01
            ),
            .none
        )
        XCTAssertEqual(
            restorer.poll(secureInput: off, currentSourceID: jiukongEnglish, at: 100 + window + 0.01),
            .dismissed
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testChoosingJiukongEnglishWhileAnotherAppHoldsSecureInputIsLeftAlone() {
        // Chrome kept secure input after the user left it; choosing English
        // in VS Code from the input menu is not Chrome's password field.
        let inVSCode = held(by: chrome, front: vscode)
        var restorer = switchedStraightToJiukongEnglish(secureInput: inVSCode)
        let window = SecureFieldSourceRestorer.confirmationWindow

        XCTAssertEqual(
            restorer.poll(secureInput: inVSCode, currentSourceID: jiukongEnglish, at: 100 + window + 0.01),
            .dismissed
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testJiukongsOwnSwitchToEnglishIsNotWatched() {
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(off)

        XCTAssertEqual(
            restorer.sourceChanged(
                to: .english,
                sourceID: jiukongEnglish,
                secureInput: chromeField,
                at: 100,
                selectedByJiukong: true
            ),
            .none
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testDirectSwitchUnderSecureKeyboardEntryIsTheUsers() {
        var restorer = SecureFieldSourceRestorer(selectedMode: .chinese)
        restorer.noteJiukongTyping(held(by: terminal, front: terminal))

        XCTAssertEqual(
            restorer.sourceChanged(
                to: .english,
                sourceID: jiukongEnglish,
                secureInput: held(by: terminal, front: terminal),
                at: 100
            ),
            .notWatched
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testShiftBackToChineseEndsTheDirectSwitchWatch() {
        var restorer = switchedStraightToJiukongEnglish()

        XCTAssertEqual(
            restorer.sourceChanged(
                to: .chinese,
                sourceID: "jiukong.Jiukong",
                secureInput: chromeField,
                at: 101,
                selectedByJiukong: true
            ),
            .superseded
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testEnglishToEnglishIsNotADisplacement() {
        var restorer = SecureFieldSourceRestorer(selectedMode: .english)
        restorer.noteJiukongTyping(off)

        XCTAssertEqual(
            restorer.sourceChanged(
                to: .english,
                sourceID: jiukongEnglish,
                secureInput: chromeField,
                at: 100
            ),
            .none
        )
        XCTAssertFalse(restorer.isWaiting)
    }

    func testShiftInAPasswordFieldDoesNotSwitchToChinese() {
        XCTAssertFalse(chromeField.allowsShiftToChinese(clientDeliversKeys: false))
        // macOS does not always name the holder or the app in front.
        XCTAssertFalse(
            held(by: nil, front: chrome).allowsShiftToChinese(clientDeliversKeys: false)
        )
        XCTAssertFalse(
            held(by: chrome, front: nil).allowsShiftToChinese(clientDeliversKeys: false)
        )
    }

    func testShiftOutsideAPasswordFieldSwitchesToChinese() {
        XCTAssertTrue(off.allowsShiftToChinese(clientDeliversKeys: false))
        // Chrome can keep secure input on after the user moved to VS Code.
        XCTAssertTrue(
            held(by: chrome, front: vscode).allowsShiftToChinese(clientDeliversKeys: false)
        )
    }

    func testShiftUnderSecureKeyboardEntrySwitchesToChinese() {
        XCTAssertTrue(
            held(by: terminal, front: terminal).allowsShiftToChinese(clientDeliversKeys: true)
        )
    }

    func testSecureInputLeftOnTooLongGivesUp() {
        var restorer = displacedByPasswordField()
        let limit = SecureFieldSourceRestorer.maximumWait

        XCTAssertEqual(restorer.poll(secureInput: chromeField, currentSourceID: abc, at: 100 + limit), .none)
        XCTAssertEqual(
            restorer.poll(secureInput: chromeField, currentSourceID: abc, at: 100 + limit + 0.1),
            .gaveUp
        )
        XCTAssertFalse(restorer.isWaiting)
    }
}
