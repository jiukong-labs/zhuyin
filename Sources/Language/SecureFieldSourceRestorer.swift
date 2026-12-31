import Foundation

/// Brings Jiukong back after a password field made macOS switch to an
/// ASCII-capable source such as ABC.
///
/// A password field turns on secure event input and allows only
/// ASCII-capable input sources, so macOS selects one. macOS restores the
/// previous source after its own password prompts, but a Chrome password
/// field that lost focus to Outlook left Outlook on ABC until the user chose
/// Jiukong again. Only a switch that coincided with secure input starting is
/// undone: a switch made while secure input was already on while Jiukong was
/// typing into the app holding it, such as under Terminal's Secure Keyboard
/// Entry, was the user's.
///
/// Chrome can keep secure input on after the user has moved to another app,
/// so the password field also counts as ended once an app other than the
/// one holding it is in front.
///
/// Since Jiukong English is ASCII-capable, macOS can also pick it for the
/// password field straight from Chinese, without ABC in between. On
/// 2026-12-08 that left VS Code in English after a Chrome password field
/// until the user pressed Shift. That switch is watched the same way, but
/// only when the password field is in front: Jiukong's own selections and a
/// choice from the input menu, made while another app holds secure input,
/// stay as chosen.
struct SecureFieldSourceRestorer {
    /// How long after the switch secure input may still turn on for the
    /// switch to count as the password field's.
    static let confirmationWindow: TimeInterval = 0.5
    /// Gives macOS the first chance to restore the source itself, and lets
    /// focus move between two password fields without a restore in between.
    static let restoreDelay: TimeInterval = 0.3
    /// Ignores the activation caused by selecting Jiukong English itself.
    /// A later activation means the client has moved to another text context,
    /// where macOS can decide whether the original non-ASCII mode is allowed.
    static let activationRestoreDelay: TimeInterval = 0.5
    /// Secure input left on this long is no longer a password being typed.
    static let maximumWait: TimeInterval = 600

    /// Secure event input and the frontmost app at one moment.
    struct SecureInput: Equatable {
        static let off = SecureInput(enabled: false, holderPID: nil, frontmostPID: nil)

        /// Whether any process has secure event input on.
        var enabled: Bool
        /// The app holding secure input, when macOS reports it.
        var holderPID: pid_t?
        /// The frontmost app, when known.
        var frontmostPID: pid_t?

        /// Secure input is on in the app in front, which is where a password
        /// field or Secure Keyboard Entry the user is typing into lives. An
        /// unknown holder or front app counts as that app.
        var heldByFrontmostApp: Bool {
            guard enabled else {
                return false
            }
            guard let holderPID, let frontmostPID else {
                return true
            }
            return holderPID == frontmostPID
        }

        /// Whether a Shift tap may switch to Chinese now.
        ///
        /// While a password is typed, macOS hides key presses from Jiukong:
        /// the client hands over the Shift edges but no key-down, and the
        /// polled key state stays empty. Shift held for a capital letter then
        /// looks exactly like a lone tap. On 2026-12-31 every capital in a
        /// Chrome password field switched to Chinese that way and spoiled the
        /// password. A client that does hand over its keys during secure
        /// input, as Terminal does under Secure Keyboard Entry, still shows
        /// chords as chords, so its lone taps count.
        func allowsShiftToChinese(clientDeliversKeys: Bool) -> Bool {
            !heldByFrontmostApp || clientDeliversKeys
        }
    }

    enum Outcome: Equatable {
        /// Still waiting, or nothing to do.
        case none
        /// Prefer Jiukong's ASCII-capable English mode to a system layout.
        /// The displacement remains watched so the original mode can return.
        case preferEnglish
        /// Select this Jiukong mode again.
        case restore(LanguageMode)
        /// A new text context appeared while Jiukong English was standing in.
        /// Try the original mode, but keep watching if macOS refuses it.
        case tryRestore(LanguageMode)
        /// Secure input never started; the user chose that source.
        case dismissed
        /// Secure input was already on in the app Jiukong was typing into,
        /// so the switch was the user's.
        case notWatched
        /// The source changed to something else; leave it.
        case superseded
        /// Secure input stayed on too long.
        case gaveUp
    }

    private struct Displacement {
        var mode: LanguageMode
        var sourceID: String?
        var startedAt: TimeInterval
        var confirmed: Bool
        /// Only secure input held by the app in front confirms this one.
        var requiresFieldInFront = false
        /// The app that held secure input while it was in front.
        var fieldAppPID: pid_t?
        var fieldEndedAt: TimeInterval?
        var englishRequested = false
        var englishSelectedAt: TimeInterval?
        var englishContextID: String?

        mutating func noteFieldApp(_ secureInput: SecureInput) {
            guard fieldAppPID == nil,
                  secureInput.enabled,
                  let holderPID = secureInput.holderPID,
                  holderPID == secureInput.frontmostPID else {
                return
            }
            fieldAppPID = holderPID
        }

        func fieldHasEnded(_ secureInput: SecureInput) -> Bool {
            guard secureInput.enabled else {
                return true
            }
            // The holder in front again, as a locked screen's loginwindow
            // is, keeps the field going.
            guard let fieldAppPID,
                  let frontmostPID = secureInput.frontmostPID,
                  frontmostPID != secureInput.holderPID else {
                return false
            }
            return frontmostPID != fieldAppPID
        }
    }

    private var selectedMode: LanguageMode?
    private var secureInputWhileTyping = false
    private var displacement: Displacement?

    var isWaiting: Bool {
        displacement != nil
    }

    init(selectedMode: LanguageMode?) {
        self.selectedMode = selectedMode
    }

    /// Samples secure input as a key reaches Jiukong, before any password
    /// field could have taken over.
    mutating func noteJiukongTyping(_ secureInput: SecureInput) {
        secureInputWhileTyping = secureInput.heldByFrontmostApp
    }

    /// A Jiukong controller activated. A Chrome page whose password field
    /// already has focus activates Jiukong just after turning secure input
    /// on and just before macOS selects ABC, so an activation before the
    /// displacement only clears the sample. Once Jiukong English stands in,
    /// a later activation is a safe opportunity to ask macOS for the original
    /// mode again; a still-secure field can refuse it.
    mutating func noteJiukongActivated(
        _ secureInput: SecureInput,
        contextID: String,
        currentSourceID: String?,
        at now: TimeInterval
    ) -> Outcome {
        if !secureInput.heldByFrontmostApp {
            secureInputWhileTyping = false
        }
        guard var displacement,
              displacement.confirmed,
              displacement.sourceID == currentSourceID,
              let englishSelectedAt = displacement.englishSelectedAt,
              now - englishSelectedAt >= Self.activationRestoreDelay else {
            return .none
        }
        guard displacement.englishContextID != contextID else {
            return .none
        }
        displacement.englishContextID = contextID
        self.displacement = displacement
        return .tryRestore(displacement.mode)
    }

    /// `mode` is nil for a source other than Jiukong. `selectedByJiukong`
    /// reports a change Jiukong itself asked for. `contextID` names the text
    /// context active at the change.
    mutating func sourceChanged(
        to mode: LanguageMode?,
        sourceID: String?,
        secureInput: SecureInput,
        at now: TimeInterval,
        selectedByJiukong: Bool = false,
        contextID: String? = nil
    ) -> Outcome {
        let previous = selectedMode
        selectedMode = mode

        if var displacement {
            if displacement.englishRequested, mode == .english {
                displacement.sourceID = sourceID
                displacement.englishSelectedAt = now
                displacement.fieldEndedAt = nil
                self.displacement = displacement
                return .none
            }
            if mode != nil {
                return endWaiting(.superseded)
            }
            return displacement.sourceID == sourceID ? .none : endWaiting(.superseded)
        }
        if mode == .english, previous == .chinese, !selectedByJiukong {
            return watchSwitchToEnglish(
                from: .chinese,
                sourceID: sourceID,
                secureInput: secureInput,
                at: now,
                contextID: contextID
            )
        }
        if mode != nil {
            return .none
        }
        guard let previous else {
            return .none
        }
        guard !secureInputWhileTyping else {
            return .notWatched
        }
        var displacement = Displacement(
            mode: previous,
            sourceID: sourceID,
            startedAt: now,
            confirmed: secureInput.enabled
        )
        displacement.noteFieldApp(secureInput)
        self.displacement = displacement
        return preferEnglishIfConfirmed()
    }

    mutating func poll(
        secureInput: SecureInput,
        currentSourceID: String?,
        at now: TimeInterval
    ) -> Outcome {
        guard var displacement else {
            return .none
        }
        guard currentSourceID == displacement.sourceID else {
            return endWaiting(.superseded)
        }
        if !displacement.confirmed {
            let confirms = displacement.requiresFieldInFront
                ? secureInput.heldByFrontmostApp
                : secureInput.enabled
            guard confirms else {
                if now - displacement.startedAt > Self.confirmationWindow {
                    return endWaiting(.dismissed)
                }
                return .none
            }
            displacement.confirmed = true
        }
        // The front app can lag the switch by a moment, so the field's app
        // is taken from the first poll that sees it in front.
        displacement.noteFieldApp(secureInput)
        self.displacement = displacement
        if let outcome = requestEnglishIfNeeded() {
            return outcome
        }
        if now - displacement.startedAt > Self.maximumWait {
            return endWaiting(.gaveUp)
        }
        guard displacement.fieldHasEnded(secureInput) else {
            displacement.fieldEndedAt = nil
            self.displacement = displacement
            return .none
        }
        let endedAt = displacement.fieldEndedAt ?? now
        guard now - endedAt >= Self.restoreDelay else {
            displacement.fieldEndedAt = endedAt
            self.displacement = displacement
            return .none
        }
        return endWaiting(.restore(displacement.mode))
    }

    /// A verified restore attempt selected the original Jiukong mode.
    mutating func restoreAttemptSucceeded() {
        displacement = nil
    }

    /// Records the password text context that caused Jiukong English to be
    /// selected. Re-activating that same context is not evidence that focus
    /// left the password field.
    mutating func noteEnglishSelectionContext(_ contextID: String?) {
        displacement?.englishContextID = contextID
    }

    /// macOS selected Jiukong English itself, as it can for a password
    /// field. Watch it like a switch to ABC that Jiukong English then
    /// replaced, so the field's end restores the previous mode.
    private mutating func watchSwitchToEnglish(
        from previous: LanguageMode,
        sourceID: String?,
        secureInput: SecureInput,
        at now: TimeInterval,
        contextID: String?
    ) -> Outcome {
        guard !secureInputWhileTyping else {
            return .notWatched
        }
        var displacement = Displacement(
            mode: previous,
            sourceID: sourceID,
            startedAt: now,
            confirmed: secureInput.heldByFrontmostApp,
            requiresFieldInFront: true,
            englishRequested: true,
            englishSelectedAt: now,
            englishContextID: contextID
        )
        displacement.noteFieldApp(secureInput)
        self.displacement = displacement
        return .none
    }

    private mutating func preferEnglishIfConfirmed() -> Outcome {
        guard displacement?.confirmed == true else {
            return .none
        }
        return requestEnglishIfNeeded() ?? .none
    }

    private mutating func requestEnglishIfNeeded() -> Outcome? {
        guard var displacement,
              !displacement.englishRequested else {
            return nil
        }
        displacement.englishRequested = true
        self.displacement = displacement
        return .preferEnglish
    }

    private mutating func endWaiting(_ outcome: Outcome) -> Outcome {
        guard displacement != nil else {
            return .none
        }
        displacement = nil
        return outcome
    }
}
