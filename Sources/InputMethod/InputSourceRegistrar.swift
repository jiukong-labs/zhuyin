import Carbon
import Foundation

struct RegisteredInputSource {
    let identifier: String
    let localizedName: String
    let type: String
}

enum InputSourceRegistrationError: LocalizedError {
    case registrationFailed(OSStatus)
    case enablingFailed(OSStatus)
    case disablingFailed(OSStatus)
    case selectionFailed(OSStatus)
    case unavailableBundleIDProperty
    case unavailableInputSourceIDProperty
    case inputSourceNotFound(String)
    case inputSourceMetadataMismatch(String)

    var errorDescription: String? {
        switch self {
        case let .registrationFailed(status):
            return "TISRegisterInputSource failed with OSStatus \(status)."
        case let .enablingFailed(status):
            return "TISEnableInputSource failed with OSStatus \(status)."
        case let .disablingFailed(status):
            return "TISDisableInputSource failed with OSStatus \(status)."
        case let .selectionFailed(status):
            return "TISSelectInputSource failed with OSStatus \(status)."
        case .unavailableBundleIDProperty:
            return "The macOS SDK did not provide kTISPropertyBundleID."
        case .unavailableInputSourceIDProperty:
            return "The macOS SDK did not provide kTISPropertyInputSourceID."
        case let .inputSourceNotFound(identifier):
            return "macOS did not return an installed input source for \(identifier)."
        case let .inputSourceMetadataMismatch(reason):
            return "The registered input source metadata is invalid: \(reason)."
        }
    }
}

enum InputSourceRegistrar {
    static func register(
        bundleURL: URL,
        bundleIdentifier: String
    ) throws -> RegisteredInputSource {
        let status = TISRegisterInputSource(bundleURL as CFURL)
        guard status == noErr else {
            throw InputSourceRegistrationError.registrationFailed(status)
        }

        guard let source = try inputSource(identifier: bundleIdentifier) else {
            throw InputSourceRegistrationError.inputSourceNotFound(bundleIdentifier)
        }

        guard source.identifier == bundleIdentifier else {
            throw InputSourceRegistrationError.inputSourceMetadataMismatch(
                "expected source ID \(bundleIdentifier), got \(source.identifier)"
            )
        }

        guard !source.localizedName.isEmpty else {
            throw InputSourceRegistrationError.inputSourceMetadataMismatch(
                "localized name is empty"
            )
        }

        guard
            let expectedType = kTISTypeKeyboardInputMethodModeEnabled,
            source.type == expectedType as String
        else {
            throw InputSourceRegistrationError.inputSourceMetadataMismatch(
                "expected a mode-enabled keyboard input method, got \(source.type)"
            )
        }

        let enablingStatus = TISEnableInputSource(source.reference)
        guard enablingStatus == noErr else {
            throw InputSourceRegistrationError.enablingFailed(enablingStatus)
        }

        for mode in LanguageMode.allCases {
            let identifier = mode.inputSourceID(parentID: bundleIdentifier)
            guard let modeSource = try inputSource(identifier: identifier) else {
                throw InputSourceRegistrationError.inputSourceNotFound(identifier)
            }
            guard
                let expectedType = kTISTypeKeyboardInputMode,
                modeSource.type == expectedType as String
            else {
                throw InputSourceRegistrationError.inputSourceMetadataMismatch(
                    "expected \(identifier) to be a keyboard input mode, got \(modeSource.type)"
                )
            }

            let modeStatus = TISEnableInputSource(modeSource.reference)
            guard modeStatus == noErr else {
                throw InputSourceRegistrationError.enablingFailed(modeStatus)
            }
        }

        // The 久空 mode only changes the menu icon, and selecting it falls
        // back to the Chinese mode, so it must not fail registration.
        do {
            try enable(.jiukong, bundleIdentifier: bundleIdentifier)
        } catch {
            NSLog(
                "Jiukong Zhuyin could not enable its 久空 mode: %@",
                error.localizedDescription
            )
        }

        return RegisteredInputSource(
            identifier: source.identifier,
            localizedName: source.localizedName,
            type: source.type
        )
    }

    static func disable(bundleIdentifier: String) throws -> RegisteredInputSource? {
        guard let source = try inputSource(identifier: bundleIdentifier) else {
            return nil
        }

        for mode in InputSourceMode.allCases {
            let identifier = mode.inputSourceID(parentID: bundleIdentifier)
            guard let modeSource = try inputSource(identifier: identifier) else {
                continue
            }
            let modeStatus = TISDisableInputSource(modeSource.reference)
            guard modeStatus == noErr else {
                throw InputSourceRegistrationError.disablingFailed(modeStatus)
            }
        }

        let status = TISDisableInputSource(source.reference)
        guard status == noErr else {
            throw InputSourceRegistrationError.disablingFailed(status)
        }

        return RegisteredInputSource(
            identifier: source.identifier,
            localizedName: source.localizedName,
            type: source.type
        )
    }

    /// Postpones the 久空 mode for a while after macOS did not select it, so
    /// Chinese uses the Chinese mode meanwhile instead of switching sources
    /// twice on every selection.
    private static var jiukongModeRetry = JiukongModeRetry()

    /// The 久空 mode is selected, by Jiukong or from the input menu, so
    /// macOS accepts it again.
    static func noteJiukongModeSelected() {
        jiukongModeRetry.succeeded()
    }

    /// Selects the mode `style` uses for `language`.
    ///
    /// When macOS has not registered the 久空 mode, refuses to enable it, or
    /// does not select it, Chinese must still work, so the Chinese mode is
    /// selected instead and only the menu icon differs. A later selection
    /// tries the 久空 mode again once `JiukongModeRetry` allows it.
    static func select(
        language: LanguageMode,
        style: ShiftSwitchStyle,
        bundleIdentifier: String
    ) throws {
        let mode = style.inputSourceMode(for: language)
        guard mode == .jiukong else {
            try select(mode, bundleIdentifier: bundleIdentifier)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if jiukongModeRetry.allowsAttempt(at: now) {
            let failure: String
            do {
                try enable(.jiukong, bundleIdentifier: bundleIdentifier)
                try select(.jiukong, bundleIdentifier: bundleIdentifier)
                let selectedID = currentInputSourceID()
                if selectedID
                    == InputSourceMode.jiukong.inputSourceID(parentID: bundleIdentifier) {
                    jiukongModeRetry.succeeded()
                    return
                }
                failure = "macOS kept \(selectedID ?? "?")"
            } catch {
                failure = error.localizedDescription
            }
            let delay = jiukongModeRetry.failed(at: now)
            // The NSLog this replaced never showed up in `log show`, so record
            // the fallback in the persisted trace instead.
            jiukongShiftTrace(
                "久空 mode not selected (\(failure)) secureInput=\(IsSecureEventInputEnabled());"
                    + " using the Chinese mode, trying again after \(Int(delay)) s"
            )
        }
        try select(.chinese, bundleIdentifier: bundleIdentifier)
    }

    static func select(
        _ mode: InputSourceMode,
        bundleIdentifier: String
    ) throws {
        let identifier = mode.inputSourceID(parentID: bundleIdentifier)
        // Reselecting the selected mode changes nothing for the user, and
        // skipping it keeps a fallback from feeding the change observers.
        guard currentInputSourceID() != identifier else {
            return
        }
        guard let source = try inputSource(identifier: identifier) else {
            throw InputSourceRegistrationError.inputSourceNotFound(identifier)
        }

        let status = TISSelectInputSource(source.reference)
        guard status == noErr else {
            throw InputSourceRegistrationError.selectionFailed(status)
        }
        lastSelection = (identifier, ProcessInfo.processInfo.systemUptime)
    }

    /// How long after Jiukong selects a mode the change notification for it
    /// may still arrive.
    private static let selectionNoticeWindow: TimeInterval = 1
    private static var lastSelection: (identifier: String, time: TimeInterval)?

    /// Whether Jiukong itself just selected this source, so a change to it is
    /// not macOS acting on its own. Answers true once per selection.
    static func consumeOwnSelection(of identifier: String?) -> Bool {
        guard let selection = lastSelection,
              selection.identifier == identifier,
              ProcessInfo.processInfo.systemUptime - selection.time
                <= selectionNoticeWindow else {
            return false
        }
        lastSelection = nil
        return true
    }

    /// Enables a mode that an update added after the user enabled Jiukong.
    /// macOS keeps the user's enabled list, so a new mode starts disabled, and
    /// a running copy may not have listed it yet.
    private static func enable(
        _ mode: InputSourceMode,
        bundleIdentifier: String
    ) throws {
        let identifier = mode.inputSourceID(parentID: bundleIdentifier)
        var source = try inputSource(identifier: identifier)
        if source == nil {
            let status = TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
            guard status == noErr else {
                throw InputSourceRegistrationError.registrationFailed(status)
            }
            source = try inputSource(identifier: identifier)
        }
        guard let source else {
            throw InputSourceRegistrationError.inputSourceNotFound(identifier)
        }
        guard !isEnabled(source.reference) else {
            return
        }
        let status = TISEnableInputSource(source.reference)
        guard status == noErr else {
            throw InputSourceRegistrationError.enablingFailed(status)
        }
    }

    private static func isEnabled(_ source: TISInputSource) -> Bool {
        guard let rawValue = TISGetInputSourceProperty(
            source,
            kTISPropertyInputSourceIsEnabled
        ) else {
            return false
        }
        return CFBooleanGetValue(
            Unmanaged<CFBoolean>.fromOpaque(rawValue).takeUnretainedValue()
        )
    }

    private static func currentInputSourceID() -> String? {
        let inputSource = TISCopyCurrentKeyboardInputSource()
            .takeRetainedValue()
        return stringProperty(kTISPropertyInputSourceID, of: inputSource)
    }

    private struct InputSourceMetadata {
        let reference: TISInputSource
        let identifier: String
        let bundleIdentifier: String
        let localizedName: String
        let type: String
    }

    private static func inputSource(
        identifier: String
    ) throws -> InputSourceMetadata? {
        guard let inputSourceIDProperty = kTISPropertyInputSourceID else {
            throw InputSourceRegistrationError.unavailableInputSourceIDProperty
        }

        let properties = [
            inputSourceIDProperty: identifier as CFString
        ] as CFDictionary
        guard let unmanagedSources = TISCreateInputSourceList(properties, true) else {
            return nil
        }

        return readInputSources(
            from: unmanagedSources.takeRetainedValue()
        ).first(where: { $0.identifier == identifier })
    }

    private static func readInputSources(
        from sources: CFArray
    ) -> [InputSourceMetadata] {
        (0 ..< CFArrayGetCount(sources)).compactMap { index in
            guard let rawSource = CFArrayGetValueAtIndex(sources, index) else {
                return nil
            }

            let source = Unmanaged<TISInputSource>
                .fromOpaque(rawSource)
                .takeUnretainedValue()

            guard
                let identifier = stringProperty(
                    kTISPropertyInputSourceID,
                    of: source
                ),
                let bundleIdentifier = stringProperty(
                    kTISPropertyBundleID,
                    of: source
                ),
                let localizedName = stringProperty(
                    kTISPropertyLocalizedName,
                    of: source
                ),
                let type = stringProperty(
                    kTISPropertyInputSourceType,
                    of: source
                )
            else {
                return nil
            }

            return InputSourceMetadata(
                reference: source,
                identifier: identifier,
                bundleIdentifier: bundleIdentifier,
                localizedName: localizedName,
                type: type
            )
        }
    }

    private static func stringProperty(
        _ key: CFString?,
        of source: TISInputSource
    ) -> String? {
        guard
            let key,
            let rawValue = TISGetInputSourceProperty(source, key)
        else {
            return nil
        }

        return Unmanaged<CFString>
            .fromOpaque(rawValue)
            .takeUnretainedValue() as String
    }
}
