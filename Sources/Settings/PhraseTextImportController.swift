import AppKit

/// Everything one import session reads, taken once when the window opens so a
/// long paste is resolved against one consistent picture of the user's data.
struct PhraseTextImportContext {
    let source: any PhraseTextImportReadingSource
    let existingPhrases: Set<PhraseTextImportIdentity>
}

/// Adds user phrases from pasted text: one phrase per line, with each
/// character's reading looked up instead of typed.
///
/// Nothing is stored until the user confirms. The table underneath the text
/// is the preview: every phrase with the readings it would be saved under,
/// and a pop-up wherever a character has more than one.
final class PhraseTextImportController: NSObject,
                                        NSWindowDelegate,
                                        NSTableViewDataSource,
                                        NSTableViewDelegate,
                                        NSTextViewDelegate {
    private enum ColumnID {
        static let text = NSUserInterfaceItemIdentifier("import-text")
        static let reading = NSUserInterfaceItemIdentifier("import-reading")
        static let note = NSUserInterfaceItemIdentifier("import-note")
    }

    private static let analysisDelay: TimeInterval = 0.15

    private let loadContext: () -> PhraseTextImportContext?
    private let save: ([SharedPhrase]) -> Bool
    private let didSave: () -> Void

    private var context: PhraseTextImportContext?
    private var entries: [PhraseTextImportEntry] = []
    /// Phrases past `PhraseTextImport.maximumPhraseCount`, left unresolved.
    private var overflowCount = 0
    /// True when the last lookup failed, so an empty preview is not mistaken
    /// for an empty paste.
    private var lookupFailed = false
    /// The readings the user picked, by phrase text and character position, so
    /// editing the pasted text does not undo them.
    private var choices: [String: [Int: String]] = [:]

    private var window: NSWindow?
    private let textView = PhraseTextImportTextView()
    private let tableView = NSTableView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let addButton = NSButton(title: "加入", target: nil, action: nil)

    /// `loadContext` returns nil when the bundled dictionary cannot be read.
    /// `save` stores the confirmed phrases and reports whether it succeeded.
    init(
        loadContext: @escaping () -> PhraseTextImportContext?,
        save: @escaping ([SharedPhrase]) -> Bool,
        didSave: @escaping () -> Void
    ) {
        self.loadContext = loadContext
        self.save = save
        self.didSave = didSave
        super.init()
    }

    func show() {
        let window = prepareWindow()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
    }

    /// The window with a fresh snapshot of the user's data, not yet on screen.
    func prepareWindow() -> NSWindow {
        let window = existingOrNewWindow()
        context = loadContext()
        analyze()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        // The next import starts clean, and the snapshot is not kept alive
        // by a window nobody is looking at.
        cancelPendingAnalysis()
        textView.string = ""
        choices = [:]
        entries = []
        overflowCount = 0
        lookupFailed = false
        context = nil
        tableView.reloadData()
    }

    private func existingOrNewWindow() -> NSWindow {
        if let window {
            return window
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "從文字加入使用者詞"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 560, height: 460)
        window.contentView = makeContentView()
        window.center()
        self.window = window
        return window
    }

    private func makeContentView() -> NSView {
        let note = NSTextField(
            wrappingLabelWithString:
                "貼上要加入的詞，一行一個。久空會從內建字典查出每個字的注音；破音字可以在下面點選正確的讀音，按「加入」才會存進使用者詞。"
        )
        note.textColor = .secondaryLabelColor

        configureTextView()
        let textScrollView = NSScrollView()
        textScrollView.documentView = textView
        textScrollView.hasVerticalScroller = true
        textScrollView.autohidesScrollers = true
        textScrollView.borderType = .bezelBorder
        textScrollView.translatesAutoresizingMaskIntoConstraints = false

        let pasteButton = NSButton(
            title: "貼上剪貼簿內容",
            target: self,
            action: #selector(pasteFromClipboard(_:))
        )
        let clearButton = NSButton(
            title: "清除",
            target: self,
            action: #selector(clearText(_:))
        )
        let editRow = NSStackView(views: [pasteButton, clearButton])
        editRow.orientation = .horizontal
        editRow.spacing = 10

        configureTableView()
        let tableScrollView = NSScrollView()
        tableScrollView.documentView = tableView
        tableScrollView.hasVerticalScroller = true
        tableScrollView.autohidesScrollers = true
        tableScrollView.borderType = .bezelBorder
        tableScrollView.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor

        let cancelButton = NSButton(
            title: "取消",
            target: self,
            action: #selector(cancel(_:))
        )
        addButton.target = self
        addButton.action = #selector(addPhrases(_:))
        addButton.bezelColor = .controlAccentColor
        let actionSpacer = NSView()
        actionSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let actionRow = NSStackView(
            views: [actionSpacer, cancelButton, addButton]
        )
        actionRow.orientation = .horizontal
        actionRow.spacing = 10

        let stack = NSStackView(
            views: [
                note, textScrollView, editRow, tableScrollView, statusLabel,
                actionRow,
            ]
        )
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(stack)
        var constraints = [
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            textScrollView.heightAnchor.constraint(equalToConstant: 120),
            tableScrollView.heightAnchor.constraint(
                greaterThanOrEqualToConstant: 180
            ),
        ]
        for view in [
            note, textScrollView, tableScrollView, statusLabel, actionRow,
        ] as [NSView] {
            constraints.append(
                view.widthAnchor.constraint(
                    equalTo: stack.widthAnchor,
                    constant: -32
                )
            )
        }
        NSLayoutConstraint.activate(constraints)
        return container
    }

    private func configureTextView() {
        textView.delegate = self
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        // Substitutions would rewrite what the user pasted before it is read.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
    }

    private func configureTableView() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.selectionHighlightStyle = .none
        tableView.rowHeight = 30
        tableView.style = .inset
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        for (identifier, title, width, minimumWidth) in [
            (ColumnID.text, "詞", CGFloat(130), CGFloat(60)),
            (ColumnID.reading, "注音", CGFloat(320), CGFloat(120)),
            (ColumnID.note, "說明", CGFloat(160), CGFloat(80)),
        ] {
            let column = NSTableColumn(identifier: identifier)
            column.title = title
            column.width = width
            column.minWidth = minimumWidth
            tableView.addTableColumn(column)
        }
    }

    // MARK: Resolving the pasted text

    func textDidChange(_ notification: Notification) {
        cancelPendingAnalysis()
        perform(
            #selector(analyzePending),
            with: nil,
            afterDelay: Self.analysisDelay
        )
    }

    private func cancelPendingAnalysis() {
        NSObject.cancelPreviousPerformRequests(
            withTarget: self,
            selector: #selector(analyzePending),
            object: nil
        )
    }

    @objc private func analyzePending() {
        // Text still being composed is not something the user pasted yet; the
        // commit that ends the composition reports another change.
        guard !textView.hasMarkedText() else {
            return
        }
        analyze()
    }

    private func analyze() {
        cancelPendingAnalysis()
        let phrases = PhraseTextImport.phrases(in: textView.string)
        overflowCount = max(
            0,
            phrases.count - PhraseTextImport.maximumPhraseCount
        )

        var resolved: [PhraseTextImportEntry] = []
        lookupFailed = false
        if let context {
            do {
                resolved = try PhraseTextImport.entries(
                    for: Array(
                        phrases.prefix(PhraseTextImport.maximumPhraseCount)
                    ),
                    source: context.source
                )
            } catch {
                lookupFailed = true
            }
        }
        for index in resolved.indices {
            for (unitIndex, reading) in choices[resolved[index].text] ?? [:] {
                resolved[index].choose(reading, forUnitAt: unitIndex)
            }
        }
        entries = resolved
        tableView.reloadData()
        updateSummary()
    }

    private func updateSummary() {
        guard let context, !lookupFailed else {
            statusLabel.stringValue = "內建字典目前無法讀取，沒辦法查注音。"
            addButton.title = "加入"
            addButton.isEnabled = false
            return
        }

        let summary = PhraseTextImport.summary(
            of: entries,
            existing: context.existingPhrases
        )
        addButton.title = summary.addable > 0
            ? "加入 \(summary.addable) 個詞"
            : "加入"
        addButton.isEnabled = summary.addable > 0

        guard !entries.isEmpty else {
            statusLabel.stringValue = "還沒有貼上任何詞。"
            return
        }
        var parts = ["可加入 \(summary.addable) 個詞"]
        if summary.needsReview > 0 {
            parts.append("其中 \(summary.needsReview) 個有破音字，請確認讀音")
        }
        if summary.existing > 0 {
            parts.append("\(summary.existing) 個已經有了")
        }
        if summary.rejected > 0 {
            parts.append("\(summary.rejected) 個無法加入")
        }
        if overflowCount > 0 {
            parts.append(
                "一次最多 \(PhraseTextImport.maximumPhraseCount) 個，後面 \(overflowCount) 個沒有處理"
            )
        }
        statusLabel.stringValue = parts.joined(separator: "；") + "。"
    }

    // MARK: Actions

    @objc private func pasteFromClipboard(_ sender: Any?) {
        guard let pasted = NSPasteboard.general.string(forType: .string),
              !pasted.isEmpty else {
            return
        }
        window?.makeFirstResponder(textView)

        // Pasting after a last line that has no line break would glue the
        // first pasted phrase onto it.
        let existing = textView.string as NSString
        let selection = textView.selectedRange()
        var insertion = pasted
        if selection.location == existing.length,
           existing.length > 0,
           !existing.hasSuffix("\n") {
            insertion = "\n" + pasted
        }
        textView.insertText(insertion, replacementRange: selection)
    }

    @objc private func clearText(_ sender: Any?) {
        textView.string = ""
        choices = [:]
        analyze()
        window?.makeFirstResponder(textView)
    }

    @objc private func cancel(_ sender: Any?) {
        window?.close()
    }

    @objc private func readingDidChange(_ sender: NSPopUpButton) {
        let row = tableView.row(for: sender)
        guard entries.indices.contains(row),
              let reading = sender.titleOfSelectedItem,
              entries[row].choose(reading, forUnitAt: sender.tag) else {
            return
        }
        choices[entries[row].text, default: [:]][sender.tag] = reading
        Self.mark(sender, asGuess: false)

        // Only the note depends on the pick; leaving the reading cell alone
        // keeps the pop-up the user just used in place.
        let noteColumn = tableView.column(withIdentifier: ColumnID.note)
        if noteColumn >= 0 {
            tableView.reloadData(
                forRowIndexes: IndexSet(integer: row),
                columnIndexes: IndexSet(integer: noteColumn)
            )
        }
        updateSummary()
    }

    @objc private func addPhrases(_ sender: Any?) {
        // Ending the edit commits text still being composed, so what is saved
        // is what the window shows. The snapshot is taken again as well: a
        // phrase made while this window was open is no longer new.
        window?.makeFirstResponder(nil)
        context = loadContext()
        analyze()
        guard let context, !lookupFailed else {
            return
        }
        let phrases = PhraseTextImport.phrasesToSave(
            from: entries,
            existing: context.existingPhrases
        )
        guard !phrases.isEmpty else {
            return
        }

        guard save(phrases) else {
            let failure = NSAlert()
            failure.alertStyle = .critical
            failure.messageText = "無法加入這些詞"
            failure.informativeText = "資料庫目前無法寫入，既有資料仍然保留。"
            failure.addButton(withTitle: "好")
            failure.runModal()
            return
        }
        didSave()

        let done = NSAlert()
        done.messageText = "已加入 \(phrases.count) 個使用者詞"
        done.informativeText = "之後打出這些詞的注音，候選就會出現。"
        done.addButton(withTitle: "好")
        done.runModal()
        window?.close()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard entries.indices.contains(row),
              let identifier = tableColumn?.identifier else {
            return nil
        }
        let entry = entries[row]
        let status = PhraseTextImport.status(
            of: entry,
            existing: context?.existingPhrases ?? []
        )

        switch identifier {
        case ColumnID.text:
            let cell = labelCell(in: tableView, identifier: identifier)
            cell.textField?.stringValue = entry.text
            cell.toolTip = entry.text
            if case .rejected = status {
                cell.textField?.textColor = .secondaryLabelColor
            } else {
                cell.textField?.textColor = .labelColor
            }
            return cell
        case ColumnID.note:
            let cell = labelCell(in: tableView, identifier: identifier)
            let (text, color) = Self.note(for: status)
            cell.textField?.stringValue = text
            cell.toolTip = text.isEmpty ? nil : text
            cell.textField?.textColor = color
            return cell
        case ColumnID.reading:
            // Built fresh for every row: the controls differ per phrase.
            return readingView(for: entry)
        default:
            return nil
        }
    }

    /// A one-line label centered in its row. The rows are taller than text
    /// to fit the pop-ups, and a bare text field would sit at the top.
    private func labelCell(
        in tableView: NSTableView,
        identifier: NSUserInterfaceItemIdentifier
    ) -> NSTableCellView {
        if let cell = tableView.makeView(
            withIdentifier: identifier,
            owner: self
        ) as? NSTableCellView {
            return cell
        }
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false

        let cell = NSTableCellView()
        cell.identifier = identifier
        cell.textField = field
        cell.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// One control per character, in order: a pop-up where the character has
    /// several readings, plain text where it has one.
    private func readingView(for entry: PhraseTextImportEntry) -> NSView {
        var views: [NSView] = []
        for (index, unit) in entry.units.enumerated() {
            guard let reading = unit.reading else {
                let field = NSTextField(labelWithString: unit.character)
                field.textColor = .tertiaryLabelColor
                views.append(field)
                continue
            }
            guard unit.options.count > 1 else {
                let field = NSTextField(labelWithString: reading)
                field.toolTip = "「\(unit.character)」只有這個讀音"
                views.append(field)
                continue
            }

            let popUpButton = NSPopUpButton(frame: .zero, pullsDown: false)
            popUpButton.addItems(withTitles: unit.options)
            popUpButton.selectItem(withTitle: reading)
            popUpButton.tag = index
            popUpButton.target = self
            popUpButton.action = #selector(readingDidChange(_:))
            popUpButton.toolTip = "「\(unit.character)」的讀音"
            Self.mark(popUpButton, asGuess: unit.basis == .guessed)
            views.append(popUpButton)
        }

        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    /// A guessed reading is shown in the same orange as the row's note, so
    /// the character that needs checking stands out among a phrase's pop-ups.
    private static func mark(_ popUpButton: NSPopUpButton, asGuess: Bool) {
        for item in popUpButton.itemArray {
            item.attributedTitle = asGuess
                ? NSAttributedString(
                    string: item.title,
                    attributes: [
                        .foregroundColor: NSColor.systemOrange,
                        .font: popUpButton.font
                            ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
                    ]
                )
                : nil
        }
    }

    private static func note(
        for status: PhraseTextImportStatus
    ) -> (String, NSColor) {
        switch status {
        case .ready:
            return ("", .secondaryLabelColor)
        case .needsReview:
            return ("有破音字，請確認", .systemOrange)
        case .existing:
            return ("已經有了", .secondaryLabelColor)
        case .rejected(.tooShort):
            return ("至少要兩個字", .secondaryLabelColor)
        case .rejected(.tooLong):
            return (
                "超過 \(PhraseOutputPattern.maximumUnitCount) 個字",
                .secondaryLabelColor
            )
        case let .rejected(.unreadable(characters)):
            guard !characters.isEmpty else {
                return ("無法加入", .secondaryLabelColor)
            }
            let listed = characters.prefix(3).map { "「\($0)」" }.joined()
            let suffix = characters.count > 3 ? "等" : ""
            return ("\(listed)\(suffix)查不到注音", .secondaryLabelColor)
        }
    }
}

/// The input method runs without a menu bar, so nothing would otherwise turn
/// ⌘V, ⌘C, ⌘X, ⌘A, or ⌘Z into the editing command it stands for.
private final class PhraseTextImportTextView: NSTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              window?.firstResponder === self,
              let command = Self.command(for: event) else {
            return super.performKeyEquivalent(with: event)
        }

        switch command {
        case .paste:
            pasteAsPlainText(nil)
        case .copy:
            copy(nil)
        case .cut:
            cut(nil)
        case .selectAll:
            selectAll(nil)
        case .undo:
            undoManager?.undo()
        case .redo:
            undoManager?.redo()
        }
        return true
    }

    private enum Command {
        case paste, copy, cut, selectAll, undo, redo
    }

    private static func command(for event: NSEvent) -> Command? {
        let modifiers = event.modifierFlags.intersection(
            [.command, .shift, .option, .control]
        )
        guard modifiers == .command || modifiers == [.command, .shift] else {
            return nil
        }
        let isShifted = modifiers.contains(.shift)

        switch (letter(for: event), isShifted) {
        case ("v", false):
            return .paste
        case ("c", false):
            return .copy
        case ("x", false):
            return .cut
        case ("a", false):
            return .selectAll
        case ("z", false):
            return .undo
        case ("z", true):
            return .redo
        default:
            return nil
        }
    }

    /// The Latin letter the key stands for. An input source that reports
    /// something other than a letter falls back to the ANSI key position.
    private static func letter(for event: NSEvent) -> String? {
        if let characters = event.charactersIgnoringModifiers?.lowercased(),
           characters.count == 1,
           let scalar = characters.unicodeScalars.first,
           scalar.isASCII,
           scalar.properties.isAlphabetic {
            return characters
        }
        switch event.keyCode {
        case 0:
            return "a"
        case 6:
            return "z"
        case 7:
            return "x"
        case 8:
            return "c"
        case 9:
            return "v"
        default:
            return nil
        }
    }
}
