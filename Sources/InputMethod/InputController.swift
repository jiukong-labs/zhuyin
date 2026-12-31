import AppKit
import Carbon
import InputMethodKit

/// The per-client InputMethodKit controller.
@objc(JiukongInputController)
final class InputController: IMKInputController {
    private static let passThroughModifiers: NSEvent.ModifierFlags = [
        .command,
        .control,
        .function,
        .option,
        .shift
    ]

    private static let punctuationLayout = PunctuationLayout.standard

    private static let currentSelectionRange = NSRange(
        location: NSNotFound,
        length: NSNotFound
    )

    private let candidateProvider: CharacterCandidateProvider?
    private lazy var cantoneseDictionary: CantoneseDictionary? = {
        do {
            return try BundledDictionaries.shared.cantoneseDictionary()
        } catch {
            NSLog(
                "Jiukong could not load Cantonese Jyutping data: %@",
                error.localizedDescription
            )
            return nil
        }
    }()
    private let cantoneseLearning = CantoneseLearningService.shared
    private let cantoneseRanker = CandidateRanker(phraseBonus: 0)
    private lazy var candidatePresenter = CandidateWindowPresenter.shared
    private lazy var cursorIndicator = CursorIndicatorController.shared
    private let languageModeController = LanguageModeController.shared
    private let preferences = PreferencesController.shared
    private var keyboardArrangement = PreferencesController.shared.current
        .keyboardArrangement
    private lazy var inputSession = BopomofoInputSession(
        keyboardLayout: keyboardArrangement.layout
    )
    private var compositionBuffer = CompositionBuffer()
    private var shiftToggleController = ShiftToggleController()
    /// Whether this client has handed over a key while the app in front held
    /// secure input. A password field never does.
    private var deliversKeysDuringSecureInput = false
    private var reattachmentGuard = ClientReattachmentGuard()
    /// Keys typed while a recovery had the client on its temporary English
    /// source, replayed in Chinese once it returns.
    private var keysHeldDuringReattachment: [NSEvent] = []
    private var heldKeysClient: (any IMKTextInput)?
    /// Short identity for this controller instance. IMK creates one controller
    /// per client connection, so a trace that only names the client cannot
    /// show which instance actually received an event.
    private(set) lazy var traceTag: String = String(
        UInt(bitPattern: ObjectIdentifier(self).hashValue) & 0xffff,
        radix: 16
    )
    private var candidateSession: CandidateSession?
    private var candidateSyllable: BopomofoSyllable?
    private var cantoneseInput = ""
    private var isCantoneseCandidateSession = false
    /// Whether Left/Right has entered explicit text-caret positioning. The
    /// following unit is optional because an active caret at the text end has
    /// no unit on its right.
    private var isRevisionCaretActive = false
    private var revisingUnitID: UUID?
    /// The reading replaced by the currently open revision chooser. This is
    /// intentionally independent from `revisingUnitID`: candidates target the
    /// character before the caret while the latter remains the unit after it.
    private var revisionCandidateUnitID: UUID?
    /// The existing unit a not-yet-accepted candidate should be inserted
    /// before, captured when a new reading is typed while the caret is
    /// positioned via revision-focus navigation (rather than appended at the
    /// end of the buffer as usual). Cleared whenever the candidate it belongs
    /// to is accepted or abandoned.
    private var pendingInsertionAnchorUnitID: UUID?
    /// Distinguishes pronunciation revision from ordinary new input and
    /// prevents an extra Backspace after the final component from leaking into
    /// unrelated text.
    private var isEditingRevisionPronunciation = false
    private var lastCandidateAnchor: NSRect?
    /// A caret captured before the client receives its first marked text.
    /// Some web-backed editors can report the insertion point correctly only
    /// before composition begins, so keep it for the life of that composition.
    private var compositionFallbackAnchor: NSRect?
    /// The most recent click delivered for this client. This remains useful
    /// when a web editor never exposes usable text geometry at all.
    private var lastClientClickAnchor: NSRect?
    private var phraseSelectionPresentationID: UUID?
    private var savedPhraseConfirmation: SavedUserPhraseConfirmation?

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        do {
            let dictionary = try BundledDictionaries.shared.characterDictionary()
            let preferences = PreferencesController.shared
            candidateProvider = CharacterCandidateProvider(
                dictionary: dictionary,
                learning: UserLearningService.shared,
                isAutomaticLearningEnabled: {
                    preferences.current.automaticLearningEnabled
                },
                showsRareCandidates: {
                    preferences.current.showsRareCandidates
                },
                isCandidateDisplayable: {
                    CandidateTextDisplayability.canRender($0)
                }
            )
        } catch {
            candidateProvider = nil
            NSLog(
                "Jiukong Zhuyin could not load its character dictionary: %@",
                error.localizedDescription
            )
        }

        super.init(server: server, delegate: delegate, client: inputClient)

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(selectedInputSourceDidChange(_:)),
            name: Self.selectedInputSourceChangedNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(
            self,
            name: Self.selectedInputSourceChangedNotification,
            object: nil
        )
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        let eventMask: NSEvent.EventTypeMask = [
            .keyDown,
            .flagsChanged,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown
        ]
        return Int(eventMask.rawValue)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event,
              let inputClient = sender as? any IMKTextInput else {
            return false
        }
        defer { synchronizeCompositionActivity() }

        if ClientDeliveryFallback.shared.controllerReceivedEvent(self) {
            jiukongShiftTrace(
                "[\(traceTag)] fallback adopted this controller:"
                    + " its client delivered an event while another was current"
            )
        }
        SecureSystemUIGuard.shared.controllerReceivedEvent(self)

        switch event.type {
        case .flagsChanged:
            jiukongShiftTrace(
                "[\(traceTag)] flagsChanged"
                    + " keyCode=\(event.keyCode)"
                    + " raw=0x\(String(event.modifierFlags.rawValue, radix: 16))"
                    + " shift=\(event.modifierFlags.contains(.shift))"
                    + " client=\(inputClient.bundleIdentifier() ?? "?")"
                    + " mode=\(languageModeController.mode.rawValue)"
                    + " source=\(Self.currentInputSourceID() ?? "?")"
                    + " sysShift=\(Self.systemShiftIsPressed())"
                    + " [\(shiftToggleController.diagnosticState)]"
            )
            return handleModifierChange(event, inputClient: inputClient)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if shiftToggleController.isTrackingShift {
                jiukongShiftTrace(
                    "[\(traceTag)] mouseDown reset [\(shiftToggleController.diagnosticState)]"
                )
            }
            shiftToggleController.reset()
            hideSavedPhraseConfirmation()
            finishComposition(reason: .lifecycle, using: inputClient)
            let clickLocation = NSEvent.mouseLocation
            let clickAnchor = NSRect(
                x: clickLocation.x,
                y: clickLocation.y,
                width: 1,
                height: 1
            )
            lastClientClickAnchor = clickAnchor
            logCandidateAnchor(clickAnchor, source: "recordClientClick")
            return false
        case .keyDown:
            ClientDeliveryFallback.shared.clientWillHandleKeyDown(
                at: event.timestamp,
                from: self
            )
            jiukongShiftTrace(
                "[\(traceTag)] keyDown"
                    + " client=\(inputClient.bundleIdentifier() ?? "?")"
                    + " mode=\(languageModeController.mode.rawValue)"
                    + " tracking=\(shiftToggleController.isTrackingShift)"
                    + " sysShift=\(Self.systemShiftIsPressed())"
                    + " [\(shiftToggleController.diagnosticState)]"
            )
            ClientDeliveryFallback.shared.clientDeliveredKeyDown(
                at: event.timestamp,
                mode: deliveredKeyMode(),
                from: self
            )
            if reattachmentGuard.isPending,
               holdDuringReattachment(event, inputClient: inputClient) {
                return true
            }
            shiftToggleController.noteKeyDown()
            if SecureFieldSourceGuard.shared.jiukongTyping() {
                deliversKeysDuringSecureInput = true
            }
            hideSavedPhraseConfirmation()
        default:
            return false
        }

        guard languageModeController.mode == .chinese else {
            return false
        }

        if preferences.current.chineseInputScheme == .cantonese {
            return handleCantoneseInput(event, inputClient: inputClient)
        }

        adoptKeyboardArrangementIfChanged(using: inputClient)

        if let command = CompositionSelectionCommandRouter.command(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags
        ) {
            return handleCompositionSelectionCommand(
                command,
                inputClient: inputClient
            )
        }

        if let command = CompositionDeletionCommandRouter.command(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags
        ), handleCompositionDeletionCommand(
            command,
            inputClient: inputClient
        ) {
            return true
        }

        if let command = CompositionRevisionCandidateCommandRouter.command(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            hasRevisionCaret: isRevisionCaretActive,
            isChoosingCandidates:
                candidateSession?.revisionMode == .choosing
        ), handleCompositionRevisionCandidateCommand(
            command,
            inputClient: inputClient
        ) {
            return true
        }

        if !compositionBuffer.isEmpty,
           CandidateRevisionInteractionPolicy.routesCompositionCursor(
               candidateSession: candidateSession
           ),
           let command = CompositionCursorCommandRouter.command(
               keyCode: event.keyCode,
               modifierFlags: event.modifierFlags
           ) {
            handleCompositionCursorCommand(
                command,
                inputClient: inputClient
            )
            return true
        }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let resolvedKey = MacVirtualKeyResolver.key(for: event.keyCode)
        if let candidateSession,
           let command = CandidateCommandRouter.command(
               keyCode: event.keyCode,
               modifierFlags: event.modifierFlags,
               isExpanded: candidateSession.isExpanded,
               isExplicitSelectionContext:
                   candidateSession.revisionFocus != nil,
               mappedBopomofoComponent: resolvedKey.flatMap {
                   keyboardArrangement.layout.component(for: $0)
               },
               highlightedSelectionKeyIndex: candidateSession
                   .highlightedSelectionKeyIndex
           ) {
            if !CandidateRevisionInteractionPolicy.bypassesCandidateCommand(
                command,
                session: candidateSession
            ) {
                perform(command, inputClient: inputClient)
                return true
            }
        }

        if let asciiText = OptionASCIIShortcut.text(
            for: resolvedKey,
            modifierFlags: event.modifierFlags
        ) {
            // Finishing here would commit the text after the positioned caret
            // first and leave the ASCII at the end, so it is inserted at the
            // caret exactly like punctuation instead.
            if hasPositionedInsertionCaret {
                return handlePunctuation(asciiText, inputClient: inputClient)
            }
            finishComposition(
                reason: .implicitPassThrough,
                using: inputClient
            )
            commitText(asciiText, to: inputClient)
            return true
        }

        // Caps Lock does not change Bopomofo input, so it must not change
        // punctuation either. Any real shortcut modifier still passes through.
        let punctuationModifiers = modifiers.subtracting(.capsLock)
        if punctuationModifiers.subtracting(.shift).isEmpty,
           let key = MacVirtualKeyResolver.key(for: event.keyCode),
           let punctuation = Self.punctuationLayout.punctuation(
               for: key,
               shifted: punctuationModifiers.contains(.shift)
           ) {
            return handlePunctuation(punctuation, inputClient: inputClient)
        }

        if !modifiers.intersection(Self.passThroughModifiers).isEmpty {
            finishComposition(
                reason: .implicitPassThrough,
                using: inputClient
            )
            return false
        }

        guard let key = resolvedKey else {
            finishComposition(
                reason: .implicitPassThrough,
                using: inputClient
            )
            return false
        }

        if handleCandidateMode() {
            return true
        }

        if handleBufferOnlyCommand(key, inputClient: inputClient) {
            return true
        }

        // A positioned caret is about to be superseded by a freshly typed
        // reading: remember it as where the resulting candidate should be
        // inserted, rather than at the buffer's end. Left untouched (not
        // cleared) on every later keystroke of the same syllable, so a
        // backspace-and-retype mid-syllable does not lose the anchor.
        if isRevisionCaretActive, let revisingUnitID {
            pendingInsertionAnchorUnitID = revisingUnitID
        }
        isRevisionCaretActive = false
        revisingUnitID = nil
        let result = inputSession.handle(key)
        return apply(result, to: inputClient)
    }

    override func commitComposition(_ sender: Any!) {
        finishComposition(reason: .lifecycle, using: sender)
    }

    /// The input-source menu shown from the macOS input menu.
    override func menu() -> NSMenu! {
        let menu = NSMenu(title: "久空輸入法")

        let inputSchemeItem = NSMenuItem(
            title: "中文輸入",
            action: nil,
            keyEquivalent: ""
        )
        let inputSchemeMenu = NSMenu(title: "中文輸入")
        for scheme in ChineseInputScheme.allCases {
            let item = NSMenuItem(
                title: scheme.displayName,
                action: #selector(selectChineseInputScheme(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = scheme.rawValue
            item.state = preferences.current.chineseInputScheme == scheme
                ? .on : .off
            inputSchemeMenu.addItem(item)
        }
        inputSchemeItem.submenu = inputSchemeMenu
        menu.addItem(inputSchemeItem)
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "偏好設定…",
            action: #selector(showSettings(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        let updateItem: NSMenuItem
        switch UpdateController.shared.state {
        case let .updateAvailable(release, _):
            updateItem = NSMenuItem(
                title: "有新版本 \(release.version)…",
                action: #selector(checkForUpdates(_:)),
                keyEquivalent: ""
            )
        case .checking:
            updateItem = NSMenuItem(
                title: "正在檢查更新…",
                action: nil,
                keyEquivalent: ""
            )
            updateItem.isEnabled = false
        case .idle, .upToDate, .failed:
            updateItem = NSMenuItem(
                title: "檢查更新…",
                action: #selector(checkForUpdates(_:)),
                keyEquivalent: ""
            )
        }
        updateItem.target = self
        menu.addItem(updateItem)
        return menu
    }

    @objc private func selectChineseInputScheme(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let scheme = ChineseInputScheme(rawValue: rawValue),
              scheme != preferences.current.chineseInputScheme else {
            return
        }

        finishComposition(reason: .lifecycle, using: client())
        preferences.update {
            $0.chineseInputScheme = scheme
        }
    }

    /// Opening settings ends the current composition first, so text cannot be
    /// left marked in a client that is about to lose focus to the window.
    @objc private func showSettings(_ sender: Any?) {
        resetTransientInputState()
        finishComposition(reason: .lifecycle, using: client())
        SettingsWindowController.shared.show()
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        resetTransientInputState()
        finishComposition(reason: .lifecycle, using: client())

        // A person asking to check is asking about the newest release, not the
        // one this process happens to have cached. Reusing a cached offer kept
        // pointing at whichever version was newest when it was stored, so a
        // release published since then stayed invisible. Always re-fetch; the
        // controller still falls back to the cached release when the request
        // fails, so an offline Mac keeps its standing offer.
        UpdateController.shared.checkNow { state in
            UpdatePrompt.present(state)
        }
    }

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        let clientBundleIdentifier = (sender as? any IMKTextInput)?.bundleIdentifier()
        jiukongShiftTrace(
            "[\(traceTag)] activateServer"
                + " client=\(clientBundleIdentifier ?? "?")"
                + " source=\(Self.currentInputSourceID() ?? "?")"
                + " mode=\(languageModeController.mode.rawValue)"
                + " [\(shiftToggleController.diagnosticState)]"
        )
        shiftToggleController.reset()
        ClientDeliveryFallback.shared.controllerDidActivate(self)
        // Before the indicator starts, so it never shows over a payment sheet.
        SecureSystemUIGuard.shared.controllerDidActivate(
            self,
            clientBundleIdentifier: clientBundleIdentifier
        )
        SecureFieldSourceGuard.shared.jiukongActivated(contextID: traceTag)
        synchronizeLanguageModeWithCurrentInputSource()
        SystemInputSourceObserver.shared.alignSelectedModeAfterActivation()
        UserLearningService.shared.refreshCloudIfNeeded()
        startCursorIndicator()
        synchronizeCompositionActivity()
    }

    override func deactivateServer(_ sender: Any!) {
        jiukongShiftTrace(
            "[\(traceTag)] deactivateServer"
                + " client=\((sender as? any IMKTextInput)?.bundleIdentifier() ?? "?")"
                + " source=\(Self.currentInputSourceID() ?? "?")"
                + " [\(shiftToggleController.diagnosticState)]"
        )
        ClientDeliveryFallback.shared.controllerDidDeactivate(self)
        SecureSystemUIGuard.shared.controllerDidDeactivate(self)
        releaseHeldKeysAsTyped()
        resetTransientInputState()
        finishComposition(reason: .lifecycle, using: sender)
        cursorIndicator.updateCompositionActive(false)
        super.deactivateServer(sender)
    }

    override func inputControllerWillClose() {
        ClientDeliveryFallback.shared.controllerDidDeactivate(self)
        SecureSystemUIGuard.shared.controllerDidDeactivate(self)
        releaseHeldKeysAsTyped()
        resetTransientInputState()
        finishComposition(reason: .lifecycle, using: client())
        super.inputControllerWillClose()
    }

    override func hidePalettes() {
        resetTransientInputState()
        finishComposition(reason: .lifecycle, using: client())
        super.hidePalettes()
    }

    @objc private func selectedInputSourceDidChange(_ notification: Notification) {
        let mode = currentInputSourceMode()
        if reattachmentGuard.isPending, mode != .english {
            cancelPendingReattachment()
        }
        ClientDeliveryFallback.shared.inputSourceDidChange(to: mode, from: self)

        // Source changes can queue several notifications in one run-loop
        // turn. Re-read when applying, so an earlier English notification
        // cannot overwrite a Chinese selection that has already completed.
        DispatchQueue.main.async { [weak self] in
            self?.applyCurrentInputSource()
        }
    }

    private func applyCurrentInputSource() {
        let currentInputSourceID = Self.currentInputSourceID()
        let ownInputSourceID = Bundle.main.object(
            forInfoDictionaryKey: "TISInputSourceID"
        ) as? String

        if let mode = LanguageMode.mode(
            forInputSourceID: currentInputSourceID,
            parentID: ownInputSourceID
        ) {
            if languageModeController.mode != mode {
                finishComposition(reason: .lifecycle, using: client())
            }
            languageModeController.synchronize(withSystemMode: mode)
            cursorIndicator.update(mode: mode)
            synchronizeCompositionActivity()
            return
        }

        guard CandidateInputSourcePolicy.shouldFinishPresentation(
            currentInputSourceID: currentInputSourceID,
            ownInputSourceID: ownInputSourceID
        ) else {
            return
        }

        resetTransientInputState()
        finishComposition(reason: .lifecycle, using: client())
    }

    private func finishComposition(
        reason: CandidateCommitReason,
        using sender: Any?
    ) {
        defer { synchronizeCompositionActivity() }

        if hasCantoneseComposition {
            guard let inputClient = inputClient(from: sender) else {
                resetCantoneseComposition()
                discardAllComposition()
                return
            }
            flushCantoneseComposition(to: inputClient)
        }

        guard candidateSession != nil
            || inputSession.hasComposition
            || !compositionBuffer.isEmpty else {
            return
        }

        guard let inputClient = inputClient(from: sender) else {
            discardAllComposition()
            return
        }

        flushComposition(reason: reason, to: inputClient)
    }

    private func handleModifierChange(
        _ event: NSEvent,
        inputClient: any IMKTextInput
    ) -> Bool {
        // A forwarded event may describe a press that has already ended.
        // The counts and the physical Shift state come from one reading, the
        // same one polling would take, so the release identity recorded here
        // matches polling's. WindowServer's own counters advance only every
        // half second from macOS 27.2: a key typed before the press could
        // turn a tap into a chord, and a key typed during it could go unseen.
        let physicalInput = ClientDeliveryFallback.shared.physicalInputNow()
        let shouldToggle = shiftToggleController.handleFlagsChanged(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            preference: preferences.current.shiftKeyPreference,
            systemKeyDownEventCount: physicalInput?.keyPresses,
            systemFlagsChangedEventCount: physicalInput?.modifierChanges,
            systemShiftIsPressed: physicalInput?.shiftIsPressed
                ?? Self.systemShiftIsPressed(),
            eventTimestamp: event.timestamp
        )
        jiukongShiftTrace(
            "[\(traceTag)]   decision shouldToggle=\(shouldToggle)"
                + " [\(shiftToggleController.diagnosticState)]"
        )

        // Known chords suppress recovery. A counter-only rejection remains
        // recoverable from a polling tap: the callback's counter may already
        // include a key typed after this release. Both paths share identity
        // so a late callback cannot undo a switch already applied to a key.
        if let gesture = shiftToggleController.concludedGesture {
            let proceed = ClientDeliveryFallback.shared.clientPathConcludedGesture(
                gesture,
                from: self
            )
            jiukongShiftTrace(
                "[\(traceTag)]   client concluded press=\(String(format: "%.4f", gesture.pressTime))"
                    + " release=\(String(format: "%.4f", event.timestamp))"
                    + " uptime=\(String(format: "%.4f", ProcessInfo.processInfo.systemUptime))"
                    + " observedReleaseCounter=\(gesture.observedReleaseCounter.map(String.init) ?? "-")"
                    + " fallbackAlreadySwitched=\(!proceed)"
                    + " counterOnlyRejection=\(gesture.allowsFallbackRecovery)"
            )
            if !proceed {
                return false
            }
        }

        guard shouldToggle else {
            return false
        }

        toggleLanguageMode(
            using: inputClient,
            clientDeliversKeys: deliversKeysDuringSecureInput
        )
        return false
    }

    /// Switches language for a standalone Shift tap that the client never
    /// delivered, recovered by `ClientDeliveryFallback`.
    func toggleLanguageModeForUndeliveredShiftTap(_ tap: SystemShiftTap) {
        // macOS can move the whole input source elsewhere while this
        // controller still gets activated, such as Caps Lock switching to ABC.
        // Recovering a tap then would drag the input source back to Jiukong
        // behind the user's back.
        guard currentInputSourceMode() != nil else {
            return
        }
        shiftToggleController.recoveredTap(releasedAt: tap.releaseTime)
        // Polling cannot see keys during secure input, whatever the client
        // hands over, so it cannot tell this tap from a chord then.
        toggleLanguageMode(using: client(), clientDeliversKeys: false)
    }

    /// The language a delivered key was typed in. Recovery switches the
    /// selected source itself, so that style trusts the source; a language
    /// toggled inside Jiukong may differ from the source that stays selected.
    private func deliveredKeyMode() -> LanguageMode? {
        guard let selectedMode = currentInputSourceMode() else {
            return nil
        }
        switch preferences.current.shiftSwitchStyle {
        case .inputSource:
            return selectedMode
        case .withinInputMethod:
            return languageModeController.mode
        }
    }

    private func currentInputSourceMode() -> LanguageMode? {
        LanguageMode.mode(
            forInputSourceID: Self.currentInputSourceID(),
            parentID: Bundle.main.object(
                forInfoDictionaryKey: "TISInputSourceID"
            ) as? String
        )
    }

    private func toggleLanguageMode(
        using inputClient: Any?,
        clientDeliversKeys: Bool
    ) {
        cancelPendingReattachment()
        guard let currentMode = currentInputSourceMode() else { return }
        let togglesWithinInputMethod = preferences.current.shiftSwitchStyle
            .togglesWithinInputMethod(selectedMode: currentMode)
        let mode = togglesWithinInputMethod
            ? languageModeController.mode.toggled
            : currentMode.toggled
        if mode == .chinese,
           !SecureFieldSourceGuard.shared.allowsShiftToChinese(
               clientDeliversKeys: clientDeliversKeys
           ) {
            return
        }
        finishComposition(reason: .lifecycle, using: inputClient)
        if togglesWithinInputMethod {
            toggleLanguageModeWithinInputMethod(using: inputClient)
            return
        }
        jiukongShiftTrace(
            "[\(traceTag)]   toggling from=\(languageModeController.mode.rawValue)"
                + " to=\(mode.rawValue)"
                + " source=\(Self.currentInputSourceID() ?? "?")"
        )
        guard let parentID = Bundle.main.object(
            forInfoDictionaryKey: "TISInputSourceID"
        ) as? String else {
            return
        }

        do {
            try InputSourceRegistrar.select(
                language: mode,
                style: preferences.current.shiftSwitchStyle,
                bundleIdentifier: parentID
            )
        } catch {
            NSLog(
                "Jiukong Zhuyin could not select the %@ mode: %@",
                mode.rawValue,
                error.localizedDescription
            )
            return
        }

        jiukongShiftTrace(
            "[\(traceTag)]   selected ok, source now=\(Self.currentInputSourceID() ?? "?")"
        )
        guard currentInputSourceMode() == mode else { return }
        languageModeController.synchronize(withSystemMode: mode)
        cursorIndicator.update(mode: mode)
        synchronizeCompositionActivity()
        ClientDeliveryFallback.shared.languageModeSwitched(
            to: mode,
            recoversSilentClient: true
        )
    }

    /// Leaves the selected input source alone, so no client sees a source
    /// change. macOS then shows neither its own source indicator nor a new
    /// input menu icon, and Jiukong's indicators are the only feedback.
    private func toggleLanguageModeWithinInputMethod(using inputClient: Any?) {
        let mode = languageModeController.toggleWithinInputMethod()
        jiukongShiftTrace(
            "[\(traceTag)]   toggled within input method to=\(mode.rawValue)"
                + " source=\(Self.currentInputSourceID() ?? "?")"
        )
        cursorIndicator.update(mode: mode)
        synchronizeCompositionActivity()
        if !cursorIndicator.isEnabled, !SecureSystemUIGuard.shared.hidesOverlays {
            LanguageModeHUD.shared.show(
                mode: mode,
                indicator: preferences.current.cursorIndicator,
                clientWindowLevel: self.inputClient(from: inputClient)?
                    .windowLevel() ?? CGWindowLevelForKey(.normalWindow)
            )
        }
        // Nothing here gives a client a reason to stop routing keys, so a
        // silent client is only traced, as evidence for choosing this style.
        ClientDeliveryFallback.shared.languageModeSwitched(
            to: mode,
            recoversSilentClient: false
        )
    }

    /// Moves the input source to English and back to Chinese. A client that
    /// stopped handing key events to the input method after a switch to
    /// Chinese picks the input method up again on the next source change.
    func reattachSilentClient() {
        jiukongShiftTrace(
            "[\(traceTag)] reattach: source=\(Self.currentInputSourceID() ?? "?") client=\(client()?.bundleIdentifier() ?? "?")"
        )
        guard ClientDeliveryFallback.shared.isActive(self),
              currentInputSourceMode() == .chinese,
              let foregroundPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let parentID = Bundle.main.object(
                  forInfoDictionaryKey: "TISInputSourceID"
              ) as? String else {
            ClientDeliveryFallback.shared.reattachmentFinished(from: self, succeeded: false)
            return
        }

        let token = reattachmentGuard.begin()
        do {
            try InputSourceRegistrar.select(
                .english,
                bundleIdentifier: parentID
            )
        } catch {
            cancelPendingReattachment()
            NSLog(
                "Jiukong Zhuyin could not reattach a silent client: %@",
                error.localizedDescription
            )
            return
        }
        guard currentInputSourceMode() == .english else {
            cancelPendingReattachment()
            return
        }
        languageModeController.synchronize(withSystemMode: .english)
        cursorIndicator.update(mode: .english)

        // The client has to observe the English source before the switch
        // back; two selections in one turn of the run loop can reach it as
        // no change at all. The callback belongs only to this recovery and
        // this focus; subsequent user actions must not be overwritten.
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.reattachSettleDelay
        ) { [weak self] in
            guard let self, self.reattachmentGuard.contains(token) else { return }
            let isCurrentClient = ClientDeliveryFallback.shared.isActive(self)
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == foregroundPID
            guard self.reattachmentGuard.claim(
                token: token,
                currentMode: self.currentInputSourceMode(),
                isCurrentClient: isCurrentClient
            ) else {
                self.releaseHeldKeysAsTyped()
                ClientDeliveryFallback.shared.reattachmentFinished(from: self, succeeded: false)
                return
            }
            do {
                try InputSourceRegistrar.select(
                    language: .chinese,
                    style: self.preferences.current.shiftSwitchStyle,
                    bundleIdentifier: parentID
                )
                let succeeded = self.currentInputSourceMode() == .chinese
                if succeeded {
                    self.languageModeController.synchronize(withSystemMode: .chinese)
                    self.cursorIndicator.update(mode: .chinese)
                }
                ClientDeliveryFallback.shared.reattachmentFinished(
                    from: self,
                    succeeded: succeeded
                )
                jiukongShiftTrace("reattach: back to chinese")
                if succeeded {
                    self.replayHeldKeysInChinese()
                } else {
                    self.releaseHeldKeysAsTyped()
                }
            } catch {
                self.releaseHeldKeysAsTyped()
                ClientDeliveryFallback.shared.reattachmentFinished(from: self, succeeded: false)
                NSLog(
                    "Jiukong Zhuyin could not return to Chinese after reattaching: %@",
                    error.localizedDescription
                )
            }
        }
    }

    func cancelPendingReattachment() {
        guard reattachmentGuard.isPending else { return }
        reattachmentGuard.cancel()
        releaseHeldKeysAsTyped()
        ClientDeliveryFallback.shared.reattachmentFinished(from: self, succeeded: false)
        jiukongShiftTrace("[\(traceTag)] reattach: cancelled")
    }

    /// Holds a key typed during the temporary English source. Any other key
    /// first releases the held ones as typed, preserving the typing order.
    private func holdDuringReattachment(
        _ event: NSEvent,
        inputClient: any IMKTextInput
    ) -> Bool {
        let hasCommandModifier = !event.modifierFlags
            .intersection([.command, .control, .option, .function])
            .isEmpty
        guard ReattachmentKeyHold.holds(
            characters: event.characters,
            hasCommandModifier: hasCommandModifier
        ) else {
            releaseHeldKeysAsTyped()
            return false
        }
        keysHeldDuringReattachment.append(event)
        heldKeysClient = inputClient
        jiukongShiftTrace("[\(traceTag)] reattach: holding a key for chinese")
        return true
    }

    private func replayHeldKeysInChinese() {
        guard let inputClient = heldKeysClient else { return }
        let events = keysHeldDuringReattachment
        keysHeldDuringReattachment.removeAll()
        heldKeysClient = nil
        jiukongShiftTrace("[\(traceTag)] reattach: replaying \(events.count) held keys in chinese")
        for event in events where !handle(event, client: inputClient) {
            // Chinese input passes this key on; type it as the client would.
            commitText(event.characters ?? "", to: inputClient)
        }
    }

    /// The recovery did not return to Chinese, so the held keys mean what
    /// the English source would have typed.
    private func releaseHeldKeysAsTyped() {
        guard let inputClient = heldKeysClient else { return }
        let text = keysHeldDuringReattachment.compactMap(\.characters).joined()
        let count = keysHeldDuringReattachment.count
        keysHeldDuringReattachment.removeAll()
        heldKeysClient = nil
        jiukongShiftTrace("[\(traceTag)] reattach: typed \(count) held keys as english")
        commitText(text, to: inputClient)
    }

    private static let reattachSettleDelay: TimeInterval = 0.1

    /// Changing the arrangement mid-composition would reinterpret keys the user
    /// already pressed, so the current composition is finalized first.
    private func adoptKeyboardArrangementIfChanged(
        using inputClient: any IMKTextInput
    ) {
        let arrangement = preferences.current.keyboardArrangement
        guard arrangement != keyboardArrangement else {
            return
        }

        finishComposition(reason: .lifecycle, using: inputClient)
        keyboardArrangement = arrangement
        inputSession = BopomofoInputSession(keyboardLayout: arrangement.layout)
    }

    /// `SystemInputSourceObserver` is the process-wide owner of whether the
    /// indicator is showing at all, but it only reacts to the system's
    /// selected-input-source notification. Re-applying here too means a
    /// settings-window change or the bootstrap mode selected in
    /// `synchronizeLanguageModeWithCurrentInputSource()` is reflected
    /// immediately on activation instead of waiting for that notification to
    /// round-trip back.
    private func startCursorIndicator() {
        // A client keeps activating this controller even when macOS has moved
        // the input source away from Jiukong entirely, which Caps Lock does
        // when it switches to ABC. Showing the remembered 中 then tells the
        // user they are typing Chinese while the keyboard is somewhere else.
        guard currentInputSourceMode() != nil else {
            cursorIndicator.setActive(false)
            return
        }

        // Activation has already reconciled this with the selected source.
        // A language toggled inside Jiukong is not visible in that source.
        cursorIndicator.apply(preferences.current.cursorIndicator)
        cursorIndicator.update(mode: languageModeController.mode)
        cursorIndicator.setActive(true)
    }

    private var hasActiveComposition: Bool {
        hasCantoneseComposition || CompositionActivityState.isActive(
            hasCandidateSession: candidateSession != nil,
            inputSessionHasComposition: inputSession.hasComposition,
            compositionBufferIsEmpty: compositionBuffer.isEmpty
        )
    }

    private func synchronizeCompositionActivity() {
        cursorIndicator.updateCompositionActive(
            languageModeController.mode == .chinese && hasActiveComposition
        )
    }

    private func synchronizeLanguageModeWithCurrentInputSource() {
        let parentID = Bundle.main.object(
            forInfoDictionaryKey: "TISInputSourceID"
        ) as? String
        let currentInputSourceID = Self.currentInputSourceID()
        guard let mode = LanguageMode.mode(
            forInputSourceID: currentInputSourceID,
            parentID: parentID
        ) else {
            // A freshly enabled input method can initially activate through
            // its parent source. Select the concrete mode immediately so the
            // system input menu uses that mode's icon instead of the
            // application icon.
            guard currentInputSourceID == parentID,
                  let parentID else {
                return
            }
            do {
                try InputSourceRegistrar.select(
                    language: languageModeController.mode,
                    style: preferences.current.shiftSwitchStyle,
                    bundleIdentifier: parentID
                )
            } catch {
                NSLog(
                    "Jiukong Zhuyin could not select its initial mode: %@",
                    error.localizedDescription
                )
            }
            return
        }
        languageModeController.activate(
            withSystemMode: mode,
            style: preferences.current.shiftSwitchStyle
        )
    }

    private func resetTransientInputState() {
        shiftToggleController.reset()
        hideSavedPhraseConfirmation()
    }

    private func inputClient(from sender: Any?) -> (any IMKTextInput)? {
        if let inputClient = sender as? any IMKTextInput {
            return inputClient
        }

        return client()
    }

    private static let selectedInputSourceChangedNotification = Notification.Name(
        kTISNotifySelectedKeyboardInputSourceChanged as String
    )

    private static func systemShiftIsPressed() -> Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskShift)
    }

    private static func currentInputSourceID() -> String? {
        let inputSource = TISCopyCurrentKeyboardInputSource()
            .takeRetainedValue()
        guard let rawValue = TISGetInputSourceProperty(
            inputSource,
            kTISPropertyInputSourceID
        ) else {
            return nil
        }

        return Unmanaged<CFString>
            .fromOpaque(rawValue)
            .takeUnretainedValue() as String
    }

    @discardableResult
    private func apply(
        _ result: InputSessionResult,
        to inputClient: any IMKTextInput
    ) -> Bool {
        switch result.textAction {
        case .none:
            if !result.handled, !compositionBuffer.isEmpty {
                flushComposition(
                    reason: .implicitPassThrough,
                    to: inputClient
                )
            }
        case .updateMarkedText:
            captureCompositionFallbackAnchorIfNeeded(on: inputClient)
            compositionBuffer.clearSelection()
            updateMarkedComposition(on: inputClient)
        case .clearMarkedText:
            updateMarkedComposition(on: inputClient)
        case let .completeSyllable(syllable):
            compositionBuffer.clearSelection()
            beginCandidateSelection(for: syllable, inputClient: inputClient)
        case let .commitText(text):
            compositionBuffer.clearSelection()
            _ = storeLiteralReading(text)
            flushComposition(
                reason: result.handled ? .returnKey : .implicitPassThrough,
                to: inputClient
            )
        }
        return result.handled
    }

    private var hasCantoneseComposition: Bool {
        !cantoneseInput.isEmpty || isCantoneseCandidateSession
    }

    private func handleCantoneseInput(
        _ event: NSEvent,
        inputClient: any IMKTextInput
    ) -> Bool {
        let key = MacVirtualKeyResolver.key(for: event.keyCode)

        switch key {
        case .deleteBackward:
            guard !cantoneseInput.isEmpty else {
                return false
            }
            cantoneseInput.removeLast()
            refreshCantoneseCandidates(on: inputClient)
            return true

        case .escape:
            guard hasCantoneseComposition else {
                return false
            }
            discardCantoneseComposition(on: inputClient)
            return true

        case .space:
            if let session = candidateSession,
               isCantoneseCandidateSession {
                commitCantoneseCandidate(
                    session.preferredCandidate,
                    to: inputClient
                )
                return true
            }
            guard !cantoneseInput.isEmpty else {
                return false
            }
            flushCantoneseComposition(to: inputClient)
            commitText(" ", to: inputClient)
            return true

        case .returnKey, .keypadEnter:
            if let session = candidateSession,
               isCantoneseCandidateSession {
                commitCantoneseCandidate(
                    session.highlightedCandidate,
                    to: inputClient
                )
                return true
            }
            guard !cantoneseInput.isEmpty else {
                return false
            }
            flushCantoneseComposition(to: inputClient)
            return true

        default:
            break
        }

        if let digit = key?.decimalDigit, (1 ... 9).contains(digit) {
            if (1 ... 6).contains(digit),
               !cantoneseInput.isEmpty,
               cantoneseInput.last?.isNumber != true {
                cantoneseInput.append(String(digit))
                refreshCantoneseCandidates(on: inputClient)
                return true
            }

            if let session = candidateSession,
               isCantoneseCandidateSession,
               let candidate = session.candidate(
                   atSelectionKeyIndex: digit - 1
               ) {
                commitCantoneseCandidate(candidate, to: inputClient)
                return true
            }
        }

        if let session = candidateSession,
           isCantoneseCandidateSession,
           let command = CandidateCommandRouter.command(
               keyCode: event.keyCode,
               modifierFlags: event.modifierFlags,
               isExpanded: session.isExpanded,
               isExplicitSelectionContext: true
           ) {
            performCantoneseCandidateCommand(
                command,
                inputClient: inputClient
            )
            return true
        }

        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting(.capsLock)
        guard modifiers.isEmpty else {
            if hasCantoneseComposition {
                flushCantoneseComposition(to: inputClient)
            }
            return false
        }

        if let letter = key?.lowercaseASCIILetter {
            // Keep a tone digit inside the same composition so multi-syllable
            // queries such as "nei5hou2" can continue after the first tone.
            cantoneseInput.append(letter)
            refreshCantoneseCandidates(on: inputClient)
            return true
        }

        if hasCantoneseComposition {
            flushCantoneseComposition(to: inputClient)
        }
        return false
    }

    private func refreshCantoneseCandidates(
        on inputClient: any IMKTextInput
    ) {
        if isCantoneseCandidateSession {
            clearCandidatePresentation()
        }

        updateCantoneseMarkedText(on: inputClient)
        guard !cantoneseInput.isEmpty,
              let cantoneseDictionary else {
            return
        }

        var learningCache: [String: [String: CantoneseLearningRecord]] = [:]
        let candidates = cantoneseDictionary.entries(for: cantoneseInput)
            .filter { CandidateTextDisplayability.canRender($0.text) }
            .enumerated()
            .map { index, entry in
                let learningKey = CantoneseDictionary.learningKey(
                    for: entry.pronunciationSequence
                )
                let learningRecord: CantoneseLearningRecord?
                if let learningKey {
                    if learningCache[learningKey] == nil {
                        learningCache[learningKey] = cantoneseLearning.records(
                            for: learningKey
                        )
                    }
                    learningRecord = learningCache[learningKey]?[entry.text]
                } else {
                    learningRecord = nil
                }

                return Candidate(
                    text: entry.text,
                    pronunciationSequence: entry.pronunciationSequence,
                    // Cantonese words remain non-deletable built-ins. Using
                    // the character tier here lets one shared ranking policy
                    // order learned single- and multi-character candidates
                    // without turning them into user-authored Zhuyin phrases.
                    type: .character,
                    baseRank: index,
                    sourceOrder: Int64(entry.sourceOrder),
                    baseFrequency: entry.weight,
                    userFrequency: learningRecord?.selectionCount ?? 0,
                    lastUsed: learningRecord?.lastSelectedAt
                )
            }
        let rankedCandidates = cantoneseRanker.ranked(candidates)
        guard var session = CandidateSession(
            pronunciation: cantoneseInput,
            candidates: rankedCandidates
        ) else {
            return
        }

        _ = session.expand()
        candidateSession = session
        candidateSyllable = nil
        isCantoneseCandidateSession = true
        updateCantoneseMarkedText(on: inputClient)
        presentCandidates(session, inputClient: inputClient)
    }

    private func performCantoneseCandidateCommand(
        _ command: CandidateCommand,
        inputClient: any IMKTextInput
    ) {
        guard let session = candidateSession,
              isCantoneseCandidateSession else {
            return
        }

        switch CandidateCommandReducer.reduce(command, session: session) {
        case let .update(updatedSession):
            candidateSession = updatedSession
            presentCandidates(updatedSession, inputClient: inputClient)
        case let .commit(candidate, _):
            commitCantoneseCandidate(candidate, to: inputClient)
        case .cancel:
            discardCantoneseComposition(on: inputClient)
        case .deleteBackward:
            if !cantoneseInput.isEmpty {
                cantoneseInput.removeLast()
                refreshCantoneseCandidates(on: inputClient)
            }
        case .handledWithoutChange:
            break
        }
    }

    private func commitCantoneseCandidate(
        _ candidate: Candidate,
        to inputClient: any IMKTextInput
    ) {
        if preferences.current.automaticLearningEnabled,
           let learningKey = CantoneseDictionary.learningKey(
               for: candidate.pronunciationSequence
           ) {
            cantoneseLearning.recordSelection(
                text: candidate.text,
                key: learningKey
            )
        }

        resetCantoneseComposition()
        clearMarkedText(on: inputClient)
        commitText(candidate.text, to: inputClient)
        synchronizeCompositionActivity()
    }

    private func flushCantoneseComposition(
        to inputClient: any IMKTextInput
    ) {
        if let session = candidateSession,
           isCantoneseCandidateSession {
            commitCantoneseCandidate(
                session.preferredCandidate,
                to: inputClient
            )
            return
        }

        let rawText = cantoneseInput
        resetCantoneseComposition()
        clearMarkedText(on: inputClient)
        if !rawText.isEmpty {
            commitText(rawText, to: inputClient)
        }
        synchronizeCompositionActivity()
    }

    private func discardCantoneseComposition(
        on inputClient: any IMKTextInput
    ) {
        resetCantoneseComposition()
        clearMarkedText(on: inputClient)
        synchronizeCompositionActivity()
    }

    private func resetCantoneseComposition() {
        if isCantoneseCandidateSession {
            clearCandidatePresentation()
        }
        cantoneseInput = ""
        isCantoneseCandidateSession = false
    }

    private func updateCantoneseMarkedText(
        on inputClient: any IMKTextInput
    ) {
        defer { synchronizeCompositionActivity() }
        guard !cantoneseInput.isEmpty else {
            clearMarkedText(on: inputClient)
            return
        }

        captureCompositionFallbackAnchorIfNeeded(on: inputClient)
        inputClient.setMarkedText(
            cantoneseInput as NSString,
            selectionRange: NSRange(
                location: cantoneseInput.utf16.count,
                length: 0
            ),
            replacementRange: Self.currentSelectionRange
        )
    }

    private func beginCandidateSelection(
        for syllable: BopomofoSyllable,
        inputClient: any IMKTextInput
    ) {
        let pronunciation = syllable.text
        isRevisionCaretActive = false
        revisingUnitID = nil
        revisionCandidateUnitID = nil
        guard let candidateProvider else {
            NSLog("Jiukong Zhuyin character conversion is unavailable.")
            appendLiteralReading(pronunciation, to: inputClient)
            return
        }

        do {
            let candidates = try candidateProvider.candidates(
                for: pronunciation,
                phraseQueries: phraseLookupQueries(appending: pronunciation),
                uncommittedSelections: compositionBuffer
                    .uncommittedCharacterSelections()
            )
            guard let session = CandidateSession(
                pronunciation: pronunciation,
                candidates: candidates
            ) else {
                NSLog("Jiukong Zhuyin dictionary lookup returned no candidates.")
                appendLiteralReading(pronunciation, to: inputClient)
                return
            }

            lastCandidateAnchor = nil
            candidateSession = session
            candidateSyllable = syllable
            updateMarkedComposition(on: inputClient)
        } catch {
            NSLog(
                "Jiukong Zhuyin dictionary lookup failed: %@",
                error.localizedDescription
            )
            appendLiteralReading(pronunciation, to: inputClient)
        }
    }

    /// Routes phrase lookup to context ending just before the pending
    /// insertion anchor when one is set, or the trailing end of the buffer
    /// otherwise.
    private func phraseLookupQueries(
        appending pronunciation: String
    ) -> [CompositionPhraseQuery] {
        // Pronunciation revision replaces one removed character. It must not
        // absorb preceding readings into a phrase candidate while doing so.
        if isEditingRevisionPronunciation {
            return []
        }
        if let pendingInsertionAnchorUnitID {
            return compositionBuffer.phraseLookupQueries(
                appending: pronunciation,
                before: pendingInsertionAnchorUnitID,
                minimumUnitCount: 1
            )
        }
        return compositionBuffer.phraseLookupQueries(
            appending: pronunciation,
            minimumUnitCount: 1
        )
    }

    /// Revision lookup treats the focused reading as the final reading of an
    /// exact phrase query. Context ends immediately before that unit, so text
    /// after the revision caret cannot leak into the candidate list.
    private func revisionPhraseLookupQueries(
        for focusedUnit: CompositionUnit
    ) -> [CompositionPhraseQuery] {
        compositionBuffer.phraseLookupQueries(
            appending: focusedUnit.pronunciation,
            before: focusedUnit.id,
            minimumUnitCount: 1
        )
    }

    private func handleCompositionCursorCommand(
        _ command: CompositionCursorCommand,
        inputClient: any IMKTextInput
    ) {
        let targetUnitID: UUID?

        if candidateSession != nil, !isRevisionCaretActive {
            // Finish the active final reading before moving inside the buffer.
            _ = acceptPreferredCandidate(reason: .implicitPassThrough)
            if let revisingUnitID {
                // The reading just accepted landed mid-buffer (the caret had
                // been positioned there before typing it), so navigate from
                // it like any other positioned unit instead of assuming it
                // landed at the buffer's end.
                switch command {
                case .previousUnit:
                    targetUnitID = compositionBuffer.caretAnchorUnitID(
                        movingLeftFrom: revisingUnitID
                    ) ?? revisingUnitID
                case .nextUnit:
                    targetUnitID = compositionBuffer.caretAnchorUnitID(
                        movingRightFrom: revisingUnitID
                    )
                }
            } else {
                switch command {
                case .previousUnit:
                    targetUnitID = compositionBuffer.caretAnchorUnitID(
                        movingLeftFrom: nil
                    )
                case .nextUnit:
                    targetUnitID = nil
                }
            }
        } else {
            if candidateSession != nil {
                clearCandidatePresentation()
            }
            switch command {
            case .previousUnit:
                targetUnitID = compositionBuffer.caretAnchorUnitID(
                    movingLeftFrom: revisingUnitID
                ) ?? revisingUnitID
            case .nextUnit:
                if let revisingUnitID {
                    targetUnitID = compositionBuffer.caretAnchorUnitID(
                        movingRightFrom: revisingUnitID
                    )
                } else {
                    targetUnitID = nil
                }
            }
        }

        beginRevisionPositioning(
            for: targetUnitID,
            inputClient: inputClient
        )
    }

    private func beginRevisionPositioning(
        for unitID: UUID?,
        inputClient: any IMKTextInput
    ) {
        isEditingRevisionPronunciation = false
        pendingInsertionAnchorUnitID = nil
        compositionFallbackAnchor = nil
        if candidateSession != nil {
            clearCandidatePresentation()
        }
        if let unitID,
           compositionBuffer.unit(withID: unitID) == nil {
            isRevisionCaretActive = false
            revisingUnitID = nil
            updateMarkedComposition(on: inputClient)
            return
        }

        compositionBuffer.clearSelection()
        isRevisionCaretActive = true
        revisingUnitID = unitID
        candidateSyllable = nil
        updateMarkedComposition(on: inputClient)
    }

    private func handleCompositionRevisionCandidateCommand(
        _ command: CompositionRevisionCandidateCommand,
        inputClient: any IMKTextInput
    ) -> Bool {
        switch command {
        case .openCandidates:
            guard !inputSession.hasComposition,
                  candidateSession == nil,
                  isRevisionCaretActive else {
                return false
            }
            beginRevisionCandidateSelection(
                before: revisingUnitID,
                inputClient: inputClient
            )
            return true
        }
    }

    private func beginRevisionCandidateSelection(
        before caretFollowingUnitID: UUID?,
        inputClient: any IMKTextInput
    ) {
        isEditingRevisionPronunciation = false
        pendingInsertionAnchorUnitID = nil
        revisionCandidateUnitID = nil
        guard let focus = compositionBuffer.revisionFocusForCandidate(
            atCaretFollowing: caretFollowingUnitID
        ),
              let unit = compositionBuffer.unit(withID: focus.unitID),
              unit.kind == .reading else {
            updateMarkedComposition(on: inputClient)
            return
        }

        compositionBuffer.clearSelection()
        candidateSyllable = nil
        guard let candidateProvider else {
            updateMarkedComposition(on: inputClient)
            return
        }

        do {
            let candidates = try candidateProvider.candidates(
                for: unit.pronunciation,
                phraseQueries: revisionPhraseLookupQueries(for: unit),
                uncommittedSelections: compositionBuffer
                    .uncommittedCharacterSelections(excluding: unit.id)
            )
            guard var session = CandidateSession(
                pronunciation: unit.pronunciation,
                candidates: candidates,
                revisionFocus: focus
            ) else {
                updateMarkedComposition(on: inputClient)
                return
            }
            if let currentCandidate = session.candidates.first(where: {
                $0.type == .character && $0.text == unit.text
            }) {
                session.updateHighlightedCandidate(currentCandidate.id)
            }
            _ = session.expand()

            lastCandidateAnchor = nil
            revisionCandidateUnitID = unit.id
            candidateSession = session
            updateMarkedComposition(on: inputClient)
            presentCandidates(session, inputClient: inputClient)
        } catch {
            NSLog(
                "Jiukong Zhuyin revision lookup failed: %@",
                error.localizedDescription
            )
            updateMarkedComposition(on: inputClient)
        }
    }

    private func handleCompositionSelectionCommand(
        _ command: CompositionSelectionCommand,
        inputClient: any IMKTextInput
    ) -> Bool {
        // A raw syllable and an expanded candidate list still own their
        // arrows. A revision caret, however, is a valid phrase-selection
        // starting point; a compact chooser is closed before extending from
        // that focused unit.
        guard !inputSession.hasComposition else {
            return true
        }
        guard !compositionBuffer.isEmpty else {
            return false
        }

        if isEditingRevisionPronunciation {
            isEditingRevisionPronunciation = false
            pendingInsertionAnchorUnitID = nil
        }

        let selectionAnchor: CompositionPhraseSelectionAnchor =
            isRevisionCaretActive
                ? .caret(followingUnitID: revisingUnitID)
                : .bufferEdge
        if let candidateSession {
            guard candidateSession.revisionFocus != nil,
                  !candidateSession.isExpanded,
                  isRevisionCaretActive else {
                return true
            }
            clearCandidatePresentation()
        }

        let didExtendSelection: Bool
        switch command {
        case .extendLeft:
            didExtendSelection = compositionBuffer.extendSelectionLeft(
                from: selectionAnchor
            )
        case .extendRight:
            didExtendSelection = compositionBuffer.extendSelectionRight(
                from: selectionAnchor
            )
        }
        guard didExtendSelection else {
            updateMarkedComposition(on: inputClient)
            return true
        }

        isRevisionCaretActive = false
        revisingUnitID = nil
        updateMarkedComposition(on: inputClient)
        presentPhraseSelection(on: inputClient)
        return true
    }

    /// An explicit inline cursor or phrase range owns both physical deletion
    /// keys before candidate routing. Backspace reopens the reading immediately
    /// left of the cursor; forward Delete reopens the reading immediately to
    /// its right. Both remove one Bopomofo component per key press.
    private func handleCompositionDeletionCommand(
        _ command: CompositionDeletionCommand,
        inputClient: any IMKTextInput
    ) -> Bool {
        if isEditingRevisionPronunciation {
            if inputSession.hasComposition {
                _ = apply(
                    inputSession.handle(.deleteBackward),
                    to: inputClient
                )
            }
            // Once the raw reading has nothing left to remove, its revision is
            // over — the character it replaced is already gone from the
            // buffer. Restore the positioned caret at the same boundary so a
            // further Backspace resumes deleting the unit before it, instead
            // of leaving every later press silently swallowed here.
            if !inputSession.hasComposition {
                isEditingRevisionPronunciation = false
                isRevisionCaretActive = true
                revisingUnitID = pendingInsertionAnchorUnitID
                pendingInsertionAnchorUnitID = nil
                updateMarkedComposition(on: inputClient)
            }
            return true
        }

        guard !inputSession.hasComposition,
              !compositionBuffer.isEmpty,
              isRevisionCaretActive || compositionBuffer.hasSelection else {
            return false
        }

        if isRevisionCaretActive {
            switch command {
            case .deleteBackward:
                resumeEditingPreviousRevisionUnitAfterBackspace(
                    before: revisingUnitID,
                    inputClient: inputClient
                )
            case .deleteForward:
                if let revisingUnitID {
                    resumeEditingFocusedRevisionUnitAfterForwardDelete(
                        at: revisingUnitID,
                        inputClient: inputClient
                    )
                }
            }
        } else {
            if candidateSession != nil {
                clearCandidatePresentation()
            }
            _ = compositionBuffer.deleteBackward()
            isRevisionCaretActive = false
            revisingUnitID = nil
            updateMarkedComposition(on: inputClient)
        }
        return true
    }

    private func handleBufferOnlyCommand(
        _ key: KeyboardKey,
        inputClient: any IMKTextInput
    ) -> Bool {
        guard candidateSession == nil,
              !inputSession.hasComposition,
              !compositionBuffer.isEmpty
                || isEditingRevisionPronunciation else {
            return false
        }

        switch key {
        case .returnKey, .keypadEnter:
            if let phrase = compositionBuffer.selectedPhrase {
                guard candidateProvider?.addUserPhrase(
                    phrase: phrase.text,
                    pronunciationSequence: phrase.pronunciationSequence,
                    outputPattern: phrase.outputPattern
                ) == true else {
                    NSSound.beep()
                    return true
                }
                let confirmation = SavedUserPhraseConfirmation(
                    phrase: phrase.text,
                    pronunciationSequence: phrase.pronunciationSequence
                )
                revisingUnitID = compositionBuffer.collapseSelectionToEnd()
                isRevisionCaretActive = true
                updateMarkedComposition(on: inputClient)
                presentSavedPhraseConfirmation(confirmation, on: inputClient)
            } else {
                flushComposition(reason: .returnKey, to: inputClient)
            }
            return true
        case .escape:
            if isEditingRevisionPronunciation {
                isEditingRevisionPronunciation = false
                pendingInsertionAnchorUnitID = nil
                updateMarkedComposition(on: inputClient)
                return true
            }
            if isRevisionCaretActive {
                isRevisionCaretActive = false
                revisingUnitID = nil
                updateMarkedComposition(on: inputClient)
                return true
            }
            if !compositionBuffer.clearSelection() {
                compositionBuffer.discard()
            }
            updateMarkedComposition(on: inputClient)
            return true
        case .deleteBackward:
            if isRevisionCaretActive {
                resumeEditingPreviousRevisionUnitAfterBackspace(
                    before: revisingUnitID,
                    inputClient: inputClient
                )
            } else {
                compositionBuffer.deleteBackward()
                updateMarkedComposition(on: inputClient)
            }
            return true
        default:
            return false
        }
    }

    /// Returns true only when the current key was consumed by candidate mode.
    private func handleCandidateMode() -> Bool {
        guard candidateSession != nil else {
            return false
        }

        _ = acceptPreferredCandidate(reason: .implicitPassThrough)
        return false
    }

    private func perform(
        _ command: CandidateCommand,
        inputClient: any IMKTextInput
    ) {
        guard let session = candidateSession else {
            return
        }
        guard CandidateRevisionInteractionPolicy.allowsCandidateCommand(
            command,
            session: session
        ) else {
            return
        }

        switch CandidateCommandReducer.reduce(command, session: session) {
        case let .update(updatedSession):
            candidateSession = updatedSession
            updateMarkedComposition(on: inputClient)
            if updatedSession.presentsCandidatePanel {
                presentCandidates(updatedSession, inputClient: inputClient)
            }
        case let .commit(candidate, reason):
            _ = acceptCandidate(candidate, reason: reason)
            updateMarkedComposition(on: inputClient)
        case .cancel:
            if session.revisionMode == .choosing {
                returnToRevisionPositioning(
                    inputClient: inputClient
                )
            } else if session.isExpanded {
                returnToInlineCandidatePreview(
                    session,
                    inputClient: inputClient
                )
            } else {
                cancelActiveCandidate(to: inputClient)
            }
        case .deleteBackward:
            resumeEditingAfterCandidateBackspace(to: inputClient)
        case .handledWithoutChange:
            break
        }
    }

    private func returnToRevisionPositioning(
        inputClient: any IMKTextInput
    ) {
        guard candidateSession?.revisionFocus != nil else {
            cancelActiveCandidate(to: inputClient)
            return
        }
        clearCandidatePresentation()
        updateMarkedComposition(on: inputClient)
    }

    private func returnToInlineCandidatePreview(
        _ session: CandidateSession,
        inputClient: any IMKTextInput
    ) {
        var updatedSession = session
        _ = updatedSession.collapse()
        candidateSession = updatedSession
        candidatePresenter.hide(sessionID: session.id)
        updateMarkedComposition(on: inputClient)
    }

    /// Whether new text belongs before an existing unit rather than at the
    /// buffer's end. A caret positioned at the end has no following unit.
    private var hasPositionedInsertionCaret: Bool {
        pendingInsertionAnchorUnitID != nil
            || (isRevisionCaretActive && revisingUnitID != nil)
    }

    /// Punctuation ends the active reading without ending the composition: the
    /// current candidate or raw syllable is accepted into the buffer, then the
    /// mark itself is inserted at the caret as a unit that carries no reading.
    private func handlePunctuation(
        _ punctuation: String,
        inputClient: any IMKTextInput
    ) -> Bool {
        let pendingAnchorUnitID = pendingInsertionAnchorUnitID
        _ = acceptPreferredCandidate(reason: .punctuation)
        // Accepting a revision can replace the focused unit, so resolve the
        // positioned caret after acceptance has repaired its anchor.
        let insertionAnchorUnitID = pendingAnchorUnitID
            ?? (isRevisionCaretActive ? revisingUnitID : nil)
        isRevisionCaretActive = false
        revisingUnitID = nil

        if let rawText = inputSession.takeRawComposition() {
            _ = storeLiteralReading(rawText)
        }
        isEditingRevisionPronunciation = false
        pendingInsertionAnchorUnitID = nil

        compositionBuffer.clearSelection()
        if let insertionAnchorUnitID,
           compositionBuffer.insert(
               text: punctuation,
               pronunciation: punctuation,
               before: insertionAnchorUnitID,
               kind: .punctuation
           ) != nil {
            // Further punctuation or readings continue immediately after this
            // mark, before the same surviving unit on the right.
            isRevisionCaretActive = true
            revisingUnitID = insertionAnchorUnitID
        } else {
            _ = compositionBuffer.appendPunctuation(punctuation)
        }
        updateMarkedComposition(on: inputClient)
        return true
    }

    @discardableResult
    private func acceptPreferredCandidate(
        reason: CandidateCommitReason
    ) -> Bool {
        guard let session = candidateSession else {
            return false
        }

        return acceptCandidate(
            session.preferredCandidate,
            reason: session.commitReason(for: reason)
        )
    }

    @discardableResult
    private func acceptCandidate(
        _ candidate: Candidate,
        reason: CandidateCommitReason
    ) -> Bool {
        let fallbackReading = candidateSession?.pronunciation
        let revisionUnitID = revisionCandidateUnitID
        let insertionAnchorUnitID = pendingInsertionAnchorUnitID
        clearCandidatePresentation()

        if let revisionUnitID {
            let didReplace: Bool
            switch candidate.type {
            case .character:
                didReplace = compositionBuffer.replaceUnit(
                    withID: revisionUnitID,
                    candidate: candidate,
                    reason: reason
                )
            case .phrase:
                let replacementUnits = compositionBuffer
                    .replaceRevisionSuffix(
                        endingAt: revisionUnitID,
                        candidate: candidate,
                        reason: reason
                    )
                didReplace = !replacementUnits.isEmpty
                if revisingUnitID == revisionUnitID {
                    revisingUnitID = replacementUnits.first?.id
                }
            }
            guard didReplace else {
                NSLog("Jiukong Zhuyin rejected an inconsistent revision candidate.")
                return false
            }
            return true
        }

        if let insertionAnchorUnitID {
            let insertedUnits = compositionBuffer.insertCandidate(
                candidate,
                before: insertionAnchorUnitID,
                reason: reason
            )
            guard !insertedUnits.isEmpty else {
                if let fallbackReading {
                    _ = compositionBuffer.append(
                        text: fallbackReading,
                        pronunciation: fallbackReading
                    )
                }
                NSLog("Jiukong Zhuyin rejected an inconsistent insertion candidate.")
                return false
            }
            // The anchor itself keeps the caret, exactly like a text cursor
            // sitting right before it: each further reading keeps landing at
            // the same spot, so consecutively typed syllables accumulate to
            // its left in the order they were typed.
            isRevisionCaretActive = true
            revisingUnitID = insertionAnchorUnitID
            return true
        }

        guard compositionBuffer.acceptCandidate(
            candidate,
            reason: reason
        ) else {
            if let fallbackReading {
                _ = compositionBuffer.append(
                    text: fallbackReading,
                    pronunciation: fallbackReading
                )
            }
            NSLog("Jiukong Zhuyin rejected an inconsistent candidate snapshot.")
            return false
        }
        return true
    }

    private func cancelActiveCandidate(to inputClient: any IMKTextInput) {
        if isRevisionCaretActive {
            clearCandidatePresentation()
        } else {
            discardCandidateState()
        }
        updateMarkedComposition(on: inputClient)
    }

    private func resumeEditingAfterCandidateBackspace(
        to inputClient: any IMKTextInput
    ) {
        if isRevisionCaretActive {
            resumeEditingPreviousRevisionUnitAfterBackspace(
                before: revisingUnitID,
                inputClient: inputClient
            )
            return
        }
        guard let completedSyllable = candidateSyllable else {
            cancelActiveCandidate(to: inputClient)
            return
        }

        // Backspacing into the same syllable's partial composition continues
        // the same pending insertion, so its anchor must survive the reset.
        let insertionAnchorUnitID = pendingInsertionAnchorUnitID
        let wasEditingRevisionPronunciation = isEditingRevisionPronunciation
        discardCandidateState()
        pendingInsertionAnchorUnitID = insertionAnchorUnitID
        isEditingRevisionPronunciation = wasEditingRevisionPronunciation
        _ = apply(
            inputSession.resumeEditingAndDeleteBackward(completedSyllable),
            to: inputClient
        )
    }

    /// Removes the reading immediately before the revision caret, restores its
    /// exact stored pronunciation to the parser, and applies one Backspace.
    /// The following unit remains the insertion anchor, so the partial reading
    /// and its eventual replacement stay directly before it.
    private func resumeEditingPreviousRevisionUnitAfterBackspace(
        before focusedUnitID: UUID?,
        inputClient: any IMKTextInput
    ) {
        guard let unitID = compositionBuffer.readingUnitID(
            immediatelyBeforeCaretAt: focusedUnitID
        ) else {
            return
        }
        resumeEditingRevisionUnitPronunciation(
            unitID,
            insertionAnchorUnitID: focusedUnitID,
            inputClient: inputClient
        )
    }

    /// Restores the reading on the right side of the revision caret and uses
    /// the following surviving unit as its insertion anchor. A final focused
    /// unit has no anchor and naturally remains at the buffer end.
    private func resumeEditingFocusedRevisionUnitAfterForwardDelete(
        at focusedUnitID: UUID,
        inputClient: any IMKTextInput
    ) {
        resumeEditingRevisionUnitPronunciation(
            focusedUnitID,
            insertionAnchorUnitID: compositionBuffer.unitID(
                immediatelyAfter: focusedUnitID
            ),
            inputClient: inputClient
        )
    }

    /// Removes one converted reading, restores its exact pronunciation to the
    /// parser, and immediately deletes the tone component. `insertionAnchor`
    /// preserves the removed unit's original position while it is raw.
    private func resumeEditingRevisionUnitPronunciation(
        _ unitID: UUID,
        insertionAnchorUnitID: UUID?,
        inputClient: any IMKTextInput
    ) {
        guard let unit = compositionBuffer.unit(withID: unitID),
              unit.kind == .reading,
              let syllable = BopomofoSyllable(
                  pronunciation: unit.pronunciation
              ) else {
            clearCandidatePresentation()
            updateMarkedComposition(on: inputClient)
            return
        }

        clearCandidatePresentation()
        guard compositionBuffer.deleteUnit(withID: unitID) != nil else {
            updateMarkedComposition(on: inputClient)
            return
        }

        isRevisionCaretActive = false
        revisingUnitID = nil
        pendingInsertionAnchorUnitID = insertionAnchorUnitID
        isEditingRevisionPronunciation = true
        _ = apply(
            inputSession.resumeEditingAndDeleteBackward(syllable),
            to: inputClient
        )
    }

    private func discardCandidateState() {
        clearCandidatePresentation()
        isRevisionCaretActive = false
        revisingUnitID = nil
    }

    private func clearCandidatePresentation() {
        let sessionID = candidateSession?.id
        candidateSession = nil
        candidateSyllable = nil
        isCantoneseCandidateSession = false
        revisionCandidateUnitID = nil
        lastCandidateAnchor = nil
        pendingInsertionAnchorUnitID = nil
        isEditingRevisionPronunciation = false
        if let sessionID {
            candidatePresenter.hide(sessionID: sessionID)
        }
    }

    private func presentPhraseSelection(
        on inputClient: any IMKTextInput
    ) {
        guard let status = compositionBuffer.phraseSelectionStatus else {
            hidePhraseSelectionPresentation()
            return
        }

        let presentationID = phraseSelectionPresentationID ?? UUID()
        phraseSelectionPresentationID = presentationID
        candidatePresenter.presentPhraseSelection(
            id: presentationID,
            displayText: status.displayText,
            anchor: candidateAnchor(on: inputClient),
            clientWindowLevel: inputClient.windowLevel()
        )
    }

    private func hidePhraseSelectionPresentation() {
        guard let phraseSelectionPresentationID else {
            return
        }
        self.phraseSelectionPresentationID = nil
        candidatePresenter.hidePhraseSelection(
            id: phraseSelectionPresentationID
        )
    }

    private func presentSavedPhraseConfirmation(
        _ confirmation: SavedUserPhraseConfirmation,
        on inputClient: any IMKTextInput
    ) {
        savedPhraseConfirmation = confirmation
        candidatePresenter.presentSavedPhraseConfirmation(
            confirmation,
            anchor: candidateAnchor(on: inputClient),
            clientWindowLevel: inputClient.windowLevel(),
            delegate: self
        )
    }

    private func hideSavedPhraseConfirmation() {
        guard let savedPhraseConfirmation else {
            return
        }
        self.savedPhraseConfirmation = nil
        candidatePresenter.hideSavedPhraseConfirmation(
            id: savedPhraseConfirmation.id
        )
    }

    private func appendLiteralReading(
        _ pronunciation: String,
        to inputClient: any IMKTextInput
    ) {
        if let anchorUnitID = storeLiteralReading(pronunciation),
           compositionBuffer.unit(withID: anchorUnitID) != nil {
            // The anchor keeps the caret; see the matching comment in
            // `acceptCandidate`.
            isRevisionCaretActive = true
            revisingUnitID = anchorUnitID
        }
        updateMarkedComposition(on: inputClient)
    }

    /// Stores a raw reading at the positioned caret when one exists, or at
    /// the buffer end otherwise. Returning the surviving anchor lets an
    /// interactive caller keep the revision caret there; final commit callers can
    /// ignore it.
    @discardableResult
    private func storeLiteralReading(_ pronunciation: String) -> UUID? {
        isEditingRevisionPronunciation = false
        if let anchorUnitID = pendingInsertionAnchorUnitID {
            pendingInsertionAnchorUnitID = nil
            if compositionBuffer.insert(
                text: pronunciation,
                pronunciation: pronunciation,
                before: anchorUnitID
            ) != nil {
                return anchorUnitID
            }
        }

        pendingInsertionAnchorUnitID = nil
        _ = compositionBuffer.append(
            text: pronunciation,
            pronunciation: pronunciation
        )
        return nil
    }

    /// Detaches every mutable input state before calling into the client. This
    /// makes lifecycle re-entry unable to insert or learn the same text twice.
    private func flushComposition(
        reason: CandidateCommitReason,
        to inputClient: any IMKTextInput
    ) {
        defer { synchronizeCompositionActivity() }
        hidePhraseSelectionPresentation()
        _ = acceptPreferredCandidate(reason: reason)
        isRevisionCaretActive = false
        revisingUnitID = nil

        if let rawText = inputSession.takeRawComposition() {
            _ = storeLiteralReading(rawText)
        }
        isEditingRevisionPronunciation = false
        pendingInsertionAnchorUnitID = nil

        guard let snapshot = compositionBuffer.takeCommitSnapshot() else {
            return
        }

        commitText(snapshot.text, to: inputClient)
        for pendingSelection in snapshot.pendingCandidateSelections {
            candidateProvider?.recordCommittedSelection(
                pendingSelection.candidate,
                reason: pendingSelection.reason
            )
        }
    }

    private func discardAllComposition() {
        defer { synchronizeCompositionActivity() }
        resetCantoneseComposition()
        hidePhraseSelectionPresentation()
        discardCandidateState()
        _ = inputSession.discardComposition()
        compositionBuffer.discard()
    }

    private func presentCandidates(
        _ session: CandidateSession,
        inputClient: any IMKTextInput
    ) {
        candidatePresenter.present(
            session: session,
            anchor: candidateAnchor(on: inputClient),
            clientWindowLevel: inputClient.windowLevel(),
            delegate: self
        )
    }

    private func candidateAnchor(on inputClient: any IMKTextInput) -> NSRect {
        let markedRange = inputClient.markedRange()
        let localAnchorRange: NSRange
        if isRevisionCaretActive {
            localAnchorRange = compositionBuffer.markedSelectionRange(
                focusedUnitID: revisingUnitID
            )
        } else if compositionBuffer.hasSelection {
            localAnchorRange = compositionBuffer.markedSelectionRange
        } else {
            localAnchorRange = NSRange(
                location: markedRange.length,
                length: 0
            )
        }

        // A non-empty revision/phrase range is the text that must remain
        // visible. Some web-backed clients report its trailing caret on a
        // different visual line, so query the actual glyph rectangle first.
        let requestedAnchorRanges = CandidateAnchorRanges.requestedRanges(
            markedRange: markedRange,
            localAnchorRange: localAnchorRange
        )
        jiukongDebugLog(
            "candidateAnchor marked=\(NSStringFromRange(markedRange)) local=\(NSStringFromRange(localAnchorRange)) selected=\(NSStringFromRange(inputClient.selectedRange()))"
        )
        for anchorRange in requestedAnchorRanges {
            if let anchorRect = firstValidRect(
                for: anchorRange,
                inputClient: inputClient
            ) {
                lastCandidateAnchor = anchorRect
                logCandidateAnchor(anchorRect, source: "markedRange")
                return anchorRect
            }
        }

        let selectedRange = inputClient.selectedRange()
        if selectedRange.location != NSNotFound,
           let caretRect = firstValidRect(
               for: NSRange(location: selectedRange.location, length: 0),
               inputClient: inputClient
           ) {
            lastCandidateAnchor = caretRect
            logCandidateAnchor(caretRect, source: "selectedRange")
            return caretRect
        }

        if let selectionRect = visibleSelectionAnchor(on: inputClient) {
            lastCandidateAnchor = selectionRect
            logCandidateAnchor(selectionRect, source: "visibleSelection")
            return selectionRect
        }

        if let lineCharacterIndex = CandidateAnchorRanges
            .lineHeightCharacterIndex(
                markedRange: markedRange,
                localAnchorRange: localAnchorRange,
                selectedRange: selectedRange
            ) {
            var lineRect = NSRect.zero
            _ = inputClient.attributes(
                forCharacterIndex: lineCharacterIndex,
                lineHeightRectangle: &lineRect
            )
            lineRect = lineRect.standardized
            jiukongDebugLog(
                "candidateAnchor line index=\(lineCharacterIndex) rect=\(NSStringFromRect(lineRect)) valid=\(isValidAnchor(lineRect))"
            )
            if isValidAnchor(lineRect) {
                lastCandidateAnchor = lineRect
                logCandidateAnchor(lineRect, source: "lineHeight")
                return lineRect
            }
        }

        if let lastCandidateAnchor {
            logCandidateAnchor(lastCandidateAnchor, source: "lastValid")
            return lastCandidateAnchor
        }

        if let compositionFallbackAnchor {
            logCandidateAnchor(
                compositionFallbackAnchor,
                source: "precomposition"
            )
            return compositionFallbackAnchor
        }

        if let lastClientClickAnchor {
            logCandidateAnchor(lastClientClickAnchor, source: "lastClientClick")
            return lastClientClickAnchor
        }

        // No client-reported rect was trustworthy (see
        // `CandidateAnchorValidation`) and there is no prior anchor to
        // reuse. Anchoring near the mouse keeps the panel close to where
        // the user is actually looking instead of a fixed screen position,
        // matching the cursor indicator's handling of web-backed clients.
        let mouseLocation = NSEvent.mouseLocation
        let mouseAnchor = NSRect(
            x: mouseLocation.x,
            y: mouseLocation.y,
            width: 1,
            height: 1
        )
        logCandidateAnchor(mouseAnchor, source: "currentMouse")
        return mouseAnchor
    }

    private func captureCompositionFallbackAnchorIfNeeded(
        on inputClient: any IMKTextInput
    ) {
        guard compositionFallbackAnchor == nil,
              inputClient.markedRange().location == NSNotFound else {
            return
        }

        if let selectionRect = visibleSelectionAnchor(on: inputClient) {
            compositionFallbackAnchor = selectionRect
            logCandidateAnchor(selectionRect, source: "captureVisibleSelection")
            return
        }

        let selectedRange = inputClient.selectedRange()
        if selectedRange.location != NSNotFound,
           let caretRect = firstValidRect(
               for: NSRange(location: selectedRange.location, length: 0),
               inputClient: inputClient
           ) {
            compositionFallbackAnchor = caretRect
            logCandidateAnchor(caretRect, source: "captureSelectedRange")
            return
        }

        if let lastClientClickAnchor {
            compositionFallbackAnchor = lastClientClickAnchor
            logCandidateAnchor(lastClientClickAnchor, source: "captureLastClick")
        }
    }

    /// macOS 14 added a selection rectangle specifically for positioning text
    /// accessories. Prefer it when the client exposes it; older or proxied
    /// clients continue through the established range queries.
    private func visibleSelectionAnchor(
        on inputClient: any IMKTextInput
    ) -> NSRect? {
        guard #available(macOS 14.0, *),
              let textInputClient = inputClient as? any NSTextInputClient,
              let rect = textInputClient.unionRectInVisibleSelectedRange?
                  .standardized,
              isValidAnchor(rect) else {
            return nil
        }
        return rect
    }

    private func firstValidRect(
        for characterRange: NSRange,
        inputClient: any IMKTextInput
    ) -> NSRect? {
        var actualRange = NSRange(location: NSNotFound, length: 0)
        let rect = inputClient.firstRect(
            forCharacterRange: characterRange,
            actualRange: &actualRange
        ).standardized
        let isValid = isValidAnchor(rect)
        jiukongDebugLog(
            "candidateAnchor firstRect requested=\(NSStringFromRange(characterRange)) actual=\(NSStringFromRange(actualRange)) rect=\(NSStringFromRect(rect)) valid=\(isValid)"
        )
        return isValid ? rect : nil
    }

    private func logCandidateAnchor(_ rect: NSRect, source: String) {
        jiukongDebugLog(
            "candidateAnchor chose source=\(source) rect=\(NSStringFromRect(rect)) mouse=\(NSStringFromPoint(NSEvent.mouseLocation))"
        )
    }

    private func isValidAnchor(_ rect: NSRect) -> Bool {
        // Outlook's web-backed editor can return a non-empty stub rect at the
        // top-left of `visibleFrame` (below the menu bar), while other clients
        // use the full-screen corner. Validate against both coordinate-space
        // boundaries before trusting the client-provided caret rectangle.
        let screenBoundaryFrames = NSScreen.screens.flatMap {
            [$0.frame, $0.visibleFrame]
        }
        return CandidateAnchorValidation.isPlausibleCaretAnchor(
            rect,
            screenFrames: screenBoundaryFrames
        )
    }

    private func updateMarkedComposition(
        on inputClient: any IMKTextInput
    ) {
        defer { synchronizeCompositionActivity() }
        if !compositionBuffer.hasSelection {
            hidePhraseSelectionPresentation()
        }
        let presentation: CompositionPresentation?
        if !isRevisionCaretActive,
           let candidateSession,
           candidateSession.revisionFocus == nil {
            presentation = CompositionPresentation.make(
                buffer: compositionBuffer,
                previewing: candidateSession.highlightedCandidate,
                insertionAnchorUnitID: pendingInsertionAnchorUnitID
            ) ?? CompositionPresentation.make(
                buffer: compositionBuffer,
                activeSuffix: candidateSession.pronunciation
            )
        } else {
            presentation = CompositionPresentation.make(
                buffer: compositionBuffer,
                activeSuffix: inputSession.markedText,
                focusedUnitID: revisingUnitID,
                insertionAnchorUnitID: pendingInsertionAnchorUnitID
            )
        }
        guard let presentation else {
            clearMarkedText(on: inputClient)
            return
        }

        let phraseRange = compositionBuffer.hasSelection
            ? presentation.selectionRange
            : nil
        let markedText: Any
        if let phraseRange {
            markedText = CompositionMarkedTextRenderer.make(
                presentation: presentation,
                highlightedRange: phraseRange,
                markAttributes: convertedTextMarkAttributes(
                    for: presentation
                )
            )
        } else if isRevisionCaretActive {
            markedText = CompositionMarkedTextRenderer.makeUnhighlighted(
                presentation: presentation
            )
        } else {
            markedText = CompositionMarkedTextRenderer.makeUnderlined(
                presentation: presentation,
                markAttributes: convertedTextMarkAttributes(
                    for: presentation
                )
            )
        }
        let clientSelectionRange = phraseRange == nil
            ? presentation.selectionRange
            : presentation.caretAfterSelectionRange
        inputClient.setMarkedText(
            markedText,
            selectionRange: clientSelectionRange,
            replacementRange: Self.currentSelectionRange
        )
    }

    private func convertedTextMarkAttributes(
        for presentation: CompositionPresentation
    ) -> [NSAttributedString.Key: Any] {
        let wholeRange = NSRange(
            location: 0,
            length: presentation.text.utf16.count
        )
        return mark(
            forStyle: Int(kTSMHiliteConvertedText),
            at: wholeRange
        ) as? [NSAttributedString.Key: Any] ?? [:]
    }

    private func clearMarkedText(on inputClient: any IMKTextInput) {
        inputClient.setMarkedText(
            "" as NSString,
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: Self.currentSelectionRange
        )
    }

    private func commitText(_ text: String, to inputClient: any IMKTextInput) {
        inputClient.insertText(
            text as NSString,
            replacementRange: Self.currentSelectionRange
        )
    }
}

extension InputController: CandidateWindowPresenterDelegate {
    func candidateWindowPresenter(
        _ presenter: CandidateWindowPresenter,
        requestsFinalizationOf sessionID: UUID
    ) {
        guard candidateSession?.id == sessionID else {
            return
        }

        if let inputClient = inputClient(from: client()) {
            if isCantoneseCandidateSession {
                flushCantoneseComposition(to: inputClient)
            } else {
                flushComposition(
                    reason: .clientHandoff,
                    to: inputClient
                )
            }
        } else {
            discardAllComposition()
        }
    }

    func candidateWindowPresenter(
        _ presenter: CandidateWindowPresenter,
        choseCandidateAt index: Int,
        sessionID: UUID
    ) {
        guard let session = candidateSession,
              session.id == sessionID,
              let candidate = session.candidate(at: index),
              let inputClient = inputClient(from: client()) else {
            return
        }

        if isCantoneseCandidateSession {
            commitCantoneseCandidate(candidate, to: inputClient)
        } else {
            _ = acceptCandidate(candidate, reason: .mouse)
            updateMarkedComposition(on: inputClient)
        }
    }

    func candidateWindowPresenter(
        _ presenter: CandidateWindowPresenter,
        requestsActionForCandidateAt index: Int,
        sessionID: UUID
    ) {
        guard !isCantoneseCandidateSession else {
            return
        }
        guard var session = candidateSession,
              session.id == sessionID,
              let candidate = session.candidate(at: index),
              let candidateProvider,
              let inputClient = inputClient(from: client()) else {
            return
        }

        let removesCandidate: Bool
        if candidate.pinned {
            guard candidateProvider.removePin(from: candidate) else {
                return
            }
            removesCandidate = false
        } else {
            // Built-in phrases are removable too: the tombstone lives in the
            // user's own database, so an updated dictionary cannot restore
            // one and a user's word list keeps converging on what they type.
            // Characters stay non-deletable; the whole reading would lose its
            // candidate.
            guard candidate.type == .phrase,
                  candidateProvider.deletePhraseCandidate(
                      phrase: candidate.text,
                      pronunciationSequence: candidate.pronunciationSequence,
                      isUserPhrase: candidate.isUserPhrase
                  ) else {
                return
            }
            removesCandidate = true
        }

        do {
            let phraseQueries: [CompositionPhraseQuery]
            if let focus = session.revisionFocus,
               let unit = compositionBuffer.unit(withID: focus.unitID) {
                phraseQueries = revisionPhraseLookupQueries(for: unit)
            } else {
                phraseQueries = phraseLookupQueries(
                    appending: session.pronunciation
                )
            }
            let refreshedCandidates = try candidateProvider.candidates(
                for: session.pronunciation,
                phraseQueries: phraseQueries,
                uncommittedSelections: compositionBuffer
                    .uncommittedCharacterSelections(
                        excluding: session.revisionFocus?.unitID
                    )
            )
            if session.replaceCandidates(refreshedCandidates) {
                candidateSession = session
                updateMarkedComposition(on: inputClient)
                presentCandidates(session, inputClient: inputClient)
                return
            }
        } catch {
            NSLog(
                "Jiukong Zhuyin could not refresh candidates after changing candidate user data: %@",
                error.localizedDescription
            )
        }

        guard removesCandidate else {
            return
        }

        let remainingCandidates = session.candidates.filter {
            $0.id != candidate.id
        }
        if session.replaceCandidates(remainingCandidates) {
            candidateSession = session
            updateMarkedComposition(on: inputClient)
            presentCandidates(session, inputClient: inputClient)
        } else {
            let pronunciation = session.pronunciation
            clearCandidatePresentation()
            appendLiteralReading(pronunciation, to: inputClient)
        }
    }

    func candidateWindowPresenter(
        _ presenter: CandidateWindowPresenter,
        requestsDeletionOf confirmation: SavedUserPhraseConfirmation
    ) {
        guard savedPhraseConfirmation?.id == confirmation.id else {
            return
        }

        let succeeded = candidateProvider?.deleteUserPhrase(
            phrase: confirmation.phrase,
            pronunciationSequence: confirmation.pronunciationSequence
        ) ?? false
        if succeeded {
            savedPhraseConfirmation = nil
        }
        presenter.resolveSavedPhraseDeletion(
            id: confirmation.id,
            succeeded: succeeded
        )
    }
}
