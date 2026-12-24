import Foundation

/// What turning pasted text into user phrases needs to know about readings.
///
/// A protocol so the rules below can be tested against a handful of
/// characters instead of the whole bundled dictionary.
protocol PhraseTextImportReadingSource {
    /// Every reading that types `character`, the most likely one first.
    /// Empty when nothing types it.
    func readings(
        for character: String
    ) throws -> [PhraseTextImportReading]

    /// The ordered readings of each of `texts` that is already a known
    /// phrase. A text nobody knows is simply absent from the answer.
    func phraseReadings(
        forTexts texts: Set<String>
    ) throws -> [String: [String]]
}

/// One way to read a character, with how strongly usage attests it.
struct PhraseTextImportReading: Equatable {
    let reading: String
    /// Everything that attests this reading: phrases that use it and how
    /// often the character is picked under it. Zero when nothing does.
    let weight: Int64
    /// The part of `weight` that comes from phrases, where the character is
    /// read inside a word rather than typed on its own.
    let phraseWeight: Int64
}

/// One character of a pasted phrase and the reading picked for it.
struct PhraseTextImportUnit: Equatable {
    /// Why `reading` is the one shown.
    enum Basis: Equatable {
        /// Punctuation: part of the phrase text, typed without a reading.
        case punctuation
        /// The character has a single reading.
        case onlyReading
        /// A known phrase that covers this character reads it this way.
        case knownPhrase
        /// One of several readings, and by far the usual one.
        case prevailing
        /// One of several readings with no clear winner. This is a guess,
        /// and the only basis the user is asked to check.
        case guessed
        /// The user picked it.
        case chosen
    }

    let character: String
    /// Every reading the user may pick, most likely first. Empty for
    /// punctuation.
    let options: [String]
    fileprivate(set) var reading: String?
    fileprivate(set) var basis: Basis
}

/// The exact identity of a user phrase: its text under its ordered readings.
struct PhraseTextImportIdentity: Hashable {
    let phrase: String
    let readings: [String]
}

/// One pasted phrase, resolved to a reading for every character or rejected
/// with the reason it cannot become a user phrase.
struct PhraseTextImportEntry: Equatable {
    enum Problem: Equatable {
        /// Fewer readings than a phrase needs: a single character.
        case tooShort
        /// More characters than a stored phrase can hold.
        case tooLong
        /// These characters are typed by no reading at all.
        case unreadable([String])
    }

    let text: String
    /// Empty when `problem` is set.
    private(set) var units: [PhraseTextImportUnit]
    let problem: Problem?

    fileprivate init(
        text: String,
        units: [PhraseTextImportUnit],
        problem: Problem?
    ) {
        self.text = text
        self.units = units
        self.problem = problem
    }

    var pronunciationSequence: [String] {
        units.compactMap(\.reading)
    }

    /// True while some reading is still Jiukong's guess among several.
    var needsReview: Bool {
        problem == nil && units.contains { $0.basis == .guessed }
    }

    var identity: PhraseTextImportIdentity? {
        guard problem == nil else {
            return nil
        }
        return PhraseTextImportIdentity(
            phrase: text,
            readings: pronunciationSequence
        )
    }

    /// The phrase as the user-phrase store accepts it, or nil if it would be
    /// refused there. Nothing is saved without passing the same validation a
    /// phrase made while typing passes.
    var sharedPhrase: SharedPhrase? {
        guard problem == nil,
              let identity = try? UserPhraseValidator.validate(
                  phrase: text,
                  pronunciationSequence: pronunciationSequence
              ), identity.phrase == text else {
            return nil
        }
        return SharedPhrase(
            phrase: identity.phrase,
            readings: identity.pronunciationSequence,
            unitPattern: identity.outputPattern.rawValue
        )
    }

    /// Records the user's pick for one character. Picking the reading already
    /// shown still counts: it confirms a guess.
    @discardableResult
    mutating func choose(_ reading: String, forUnitAt index: Int) -> Bool {
        guard problem == nil,
              units.indices.contains(index),
              units[index].basis != .punctuation,
              units[index].options.contains(reading) else {
            return false
        }
        units[index].reading = reading
        units[index].basis = .chosen
        return true
    }
}

/// What will happen to one pasted phrase when the user confirms.
enum PhraseTextImportStatus: Equatable {
    /// Will be added.
    case ready
    /// Will be added, but a reading in it is still a guess.
    case needsReview
    /// Already a user phrase under exactly these readings.
    case existing
    case rejected(PhraseTextImportEntry.Problem)
}

struct PhraseTextImportSummary: Equatable {
    /// Phrases a confirmation would add, including those still to review.
    var addable = 0
    var needsReview = 0
    var existing = 0
    var rejected = 0
}

/// Turns pasted text into user phrases: one phrase per line, each character's
/// reading looked up instead of typed.
enum PhraseTextImport {
    /// The most phrases one paste is resolved into. A list longer than this
    /// is far likelier a pasted document than a word list.
    static let maximumPhraseCount = 1_000

    /// The longest stretch inside a phrase that is looked up as a known
    /// phrase. The whole phrase is always looked up, whatever its length.
    static let maximumKnownSpanLength = 8

    /// The least evidence a reading needs before it is used without asking.
    /// One or two stray selections are noise, not usage.
    static let minimumPrevailingWeight: Int64 = 3
    /// How many times over the usual reading must outweigh every other one.
    static let prevailingRatio: Int64 = 4

    /// Whether the first of several ranked readings can be used without
    /// asking the user.
    ///
    /// It must be well attested, far ahead of every other reading, and not
    /// behind any of them inside phrases: a character typed alone a hundred
    /// times under one reading can still read another way in most words.
    static func prevails(_ readings: [PhraseTextImportReading]) -> Bool {
        guard let usual = readings.first,
              usual.weight >= minimumPrevailingWeight else {
            return false
        }
        return readings.dropFirst().allSatisfy { other in
            let (required, overflow) = other.weight
                .multipliedReportingOverflow(by: prevailingRatio)
            return !overflow
                && usual.weight >= required
                && usual.phraseWeight >= other.phraseWeight
        }
    }

    /// The phrases in `text`, in order and without repeats. White space of any
    /// kind separates them: it can never be part of a phrase, so a row copied
    /// from a spreadsheet works as well as a column.
    static func phrases(in text: String) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        var current = String.UnicodeScalarView()

        func finishCurrent() {
            guard !current.isEmpty else {
                return
            }
            let phrase = String(current).precomposedStringWithCanonicalMapping
            current = String.UnicodeScalarView()
            if seen.insert(phrase).inserted {
                result.append(phrase)
            }
        }

        for scalar in text.unicodeScalars {
            // The Unicode property, not Foundation's white-space set: that
            // set also holds the zero-width space, which web pages put
            // inside a word and which must not split it.
            if scalar.properties.isWhitespace {
                finishCurrent()
                continue
            }
            // Pasted text carries invisible scalars, such as a zero-width
            // space or an object placeholder, that belong to no character.
            if scalar.value == 0xFFFC {
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format:
                continue
            default:
                current.append(scalar)
            }
        }
        finishCurrent()
        return result
    }

    /// Resolves every phrase to a reading per character.
    ///
    /// A reading comes from the best evidence available: a known phrase that
    /// covers the character, longest phrase first, and otherwise the
    /// character's most attested reading. That one is used silently only
    /// when it clearly prevails; anything less is a guess for the user to
    /// check.
    static func entries(
        for phrases: [String],
        source: any PhraseTextImportReadingSource
    ) throws -> [PhraseTextImportEntry] {
        var readingCache: [String: [PhraseTextImportReading]] = [:]
        func readings(
            for character: String
        ) throws -> [PhraseTextImportReading] {
            if let cached = readingCache[character] {
                return cached
            }
            let readings = try source.readings(for: character)
            readingCache[character] = readings
            return readings
        }

        var drafts: [Draft] = []
        var spanTexts: Set<String> = []
        for phrase in phrases {
            let characters = Array(phrase)
            guard characters.count <= PhraseOutputPattern.maximumUnitCount else {
                drafts.append(Draft(text: phrase, problem: .tooLong))
                continue
            }

            var options: [[PhraseTextImportReading]] = []
            var unreadable: [String] = []
            var readingCount = 0
            var containsPunctuation = false
            for character in characters {
                if PhraseOutputPattern.supportedPunctuation.contains(character) {
                    options.append([])
                    containsPunctuation = true
                    continue
                }
                let key = String(character)
                let found = try readings(for: key)
                if found.isEmpty, !unreadable.contains(key) {
                    unreadable.append(key)
                }
                options.append(found)
                readingCount += 1
            }

            guard unreadable.isEmpty else {
                drafts.append(
                    Draft(text: phrase, problem: .unreadable(unreadable))
                )
                continue
            }
            guard readingCount >= (containsPunctuation ? 1 : 2) else {
                drafts.append(Draft(text: phrase, problem: .tooShort))
                continue
            }

            let draft = Draft(
                text: phrase,
                characters: characters,
                options: options
            )
            for span in draft.spans {
                spanTexts.insert(draft.text(of: span))
            }
            drafts.append(draft)
        }

        let knownPhrases = try source.phraseReadings(forTexts: spanTexts)
        return drafts.map { $0.entry(knownPhrases: knownPhrases) }
    }

    static func status(
        of entry: PhraseTextImportEntry,
        existing: Set<PhraseTextImportIdentity>
    ) -> PhraseTextImportStatus {
        if let problem = entry.problem {
            return .rejected(problem)
        }
        guard let identity = entry.identity, entry.sharedPhrase != nil else {
            return .rejected(.unreadable([]))
        }
        if existing.contains(identity) {
            return .existing
        }
        return entry.needsReview ? .needsReview : .ready
    }

    static func summary(
        of entries: [PhraseTextImportEntry],
        existing: Set<PhraseTextImportIdentity>
    ) -> PhraseTextImportSummary {
        var summary = PhraseTextImportSummary()
        for entry in entries {
            switch status(of: entry, existing: existing) {
            case .ready:
                summary.addable += 1
            case .needsReview:
                summary.addable += 1
                summary.needsReview += 1
            case .existing:
                summary.existing += 1
            case .rejected:
                summary.rejected += 1
            }
        }
        return summary
    }

    /// The phrases a confirmation saves: everything resolved that the user
    /// does not already keep under the same readings.
    static func phrasesToSave(
        from entries: [PhraseTextImportEntry],
        existing: Set<PhraseTextImportIdentity>
    ) -> [SharedPhrase] {
        entries.compactMap { entry in
            switch status(of: entry, existing: existing) {
            case .ready, .needsReview:
                return entry.sharedPhrase
            case .existing, .rejected:
                return nil
            }
        }
    }

    /// A phrase between the first pass, which collects the characters and
    /// their readings, and the second, which needs every known phrase at once.
    private struct Draft {
        let text: String
        let characters: [Character]
        let options: [[PhraseTextImportReading]]
        let problem: PhraseTextImportEntry.Problem?

        init(text: String, problem: PhraseTextImportEntry.Problem) {
            self.text = text
            characters = []
            options = []
            self.problem = problem
        }

        init(
            text: String,
            characters: [Character],
            options: [[PhraseTextImportReading]]
        ) {
            self.text = text
            self.characters = characters
            self.options = options
            problem = nil
        }

        /// Every stretch worth looking up as a known phrase, longest first
        /// and, among equals, leftmost first.
        var spans: [Range<Int>] {
            let count = characters.count
            guard count >= 2 else {
                return []
            }
            var spans: [Range<Int>] = []
            if count > PhraseTextImport.maximumKnownSpanLength {
                spans.append(0 ..< count)
            }
            let longest = min(count, PhraseTextImport.maximumKnownSpanLength)
            for length in stride(from: longest, through: 2, by: -1) {
                for start in 0 ... (count - length) {
                    spans.append(start ..< start + length)
                }
            }
            return spans
        }

        func text(of span: Range<Int>) -> String {
            String(characters[span])
        }

        private func isPunctuation(at index: Int) -> Bool {
            PhraseOutputPattern.supportedPunctuation.contains(characters[index])
        }

        func entry(
            knownPhrases: [String: [String]]
        ) -> PhraseTextImportEntry {
            if let problem {
                return PhraseTextImportEntry(
                    text: text,
                    units: [],
                    problem: problem
                )
            }

            // A longer known phrase is stronger evidence than a shorter one
            // inside it, so each takes its characters only if they are all
            // still unclaimed.
            var attested = [String?](repeating: nil, count: characters.count)
            var claimed = [Bool](repeating: false, count: characters.count)
            for span in spans {
                guard let readings = knownPhrases[text(of: span)],
                      readings.count == span.filter({
                          !isPunctuation(at: $0)
                      }).count,
                      !span.contains(where: { claimed[$0] }) else {
                    continue
                }
                var next = readings.makeIterator()
                for index in span {
                    claimed[index] = true
                    if !isPunctuation(at: index) {
                        attested[index] = next.next()
                    }
                }
            }

            let units = characters.indices.map { index in
                let character = String(characters[index])
                guard !isPunctuation(at: index) else {
                    return PhraseTextImportUnit(
                        character: character,
                        options: [],
                        reading: nil,
                        basis: .punctuation
                    )
                }

                var unitOptions = options[index].map(\.reading)
                if let reading = attested[index] {
                    if !unitOptions.contains(reading) {
                        unitOptions.append(reading)
                    }
                    return PhraseTextImportUnit(
                        character: character,
                        options: unitOptions,
                        reading: reading,
                        basis: unitOptions.count == 1
                            ? .onlyReading
                            : .knownPhrase
                    )
                }

                let basis: PhraseTextImportUnit.Basis
                if unitOptions.count == 1 {
                    basis = .onlyReading
                } else if PhraseTextImport.prevails(options[index]) {
                    basis = .prevailing
                } else {
                    basis = .guessed
                }
                return PhraseTextImportUnit(
                    character: character,
                    options: unitOptions,
                    reading: unitOptions[0],
                    basis: basis
                )
            }
            return PhraseTextImportEntry(text: text, units: units, problem: nil)
        }
    }
}

/// Readings from the bundled dictionary, extended by what this user taught
/// the input method: the readings they pick characters under, their custom
/// readings, and the phrases they already keep.
struct BundledPhraseTextImportSource: PhraseTextImportReadingSource {
    private let dictionary: CharacterDictionary
    /// Selection counts by character, then reading.
    private let selectionCounts: [String: [String: Int64]]
    private let customReadings: [String: [String]]
    private let userPhraseReadings: [String: [String]]

    init(
        dictionary: CharacterDictionary,
        characterRecords: [CharacterLearningRecord],
        customReadings: [CustomReadingRecord],
        userPhrases: [UserPhraseRecord]
    ) {
        self.dictionary = dictionary

        var countsByCharacter: [String: [String: Int64]] = [:]
        for record in characterRecords where record.selectionCount > 0 {
            countsByCharacter[record.character, default: [:]][
                record.pronunciation
            ] = record.selectionCount
        }
        selectionCounts = countsByCharacter

        var readingsByCharacter: [String: [String]] = [:]
        for record in customReadings
            where !readingsByCharacter[record.character, default: []]
                .contains(record.pronunciation) {
            readingsByCharacter[record.character, default: []]
                .append(record.pronunciation)
        }
        self.customReadings = readingsByCharacter

        // A text the user keeps under several readings answers with the one
        // they rely on most: pinned, then most used, then most recent.
        var readingsByPhrase: [String: [String]] = [:]
        for record in userPhrases.sorted(by: Self.isPreferred)
            where readingsByPhrase[record.phrase] == nil {
            readingsByPhrase[record.phrase] = record.pronunciationSequence
        }
        userPhraseReadings = readingsByPhrase
    }

    /// Ranked by usage tier first, so a reading reviewed as rare stays last,
    /// then by evidence: Jiukong's own lexicon and default selections, plus
    /// how often this user picked the character under that reading. A
    /// surname read differently from the everyday word is found this way
    /// once the user has typed it.
    func readings(
        for character: String
    ) throws -> [PhraseTextImportReading] {
        let ownCounts = selectionCounts[character] ?? [:]
        var ranked: [(tier: Int, reading: PhraseTextImportReading)] = []
        var seen: Set<String> = []
        for entry in try dictionary.readingEntries(for: character) {
            seen.insert(entry.pronunciation)
            ranked.append(
                (
                    entry.usageTier,
                    PhraseTextImportReading(
                        reading: entry.pronunciation,
                        weight: Self.sum(
                            entry.firstPartyPhraseCount,
                            entry.defaultSelectionCount,
                            ownCounts[entry.pronunciation] ?? 0
                        ),
                        phraseWeight: entry.firstPartyPhraseCount
                    )
                )
            )
        }

        // A custom reading is the user's own alias for the character, so it
        // ranks with the character's best tier and by their use of it alone.
        let bestTier = ranked.map(\.tier).min() ?? 0
        for reading in customReadings[character] ?? []
            where seen.insert(reading).inserted {
            ranked.append(
                (
                    bestTier,
                    PhraseTextImportReading(
                        reading: reading,
                        weight: ownCounts[reading] ?? 0,
                        phraseWeight: 0
                    )
                )
            )
        }

        // The sort is stable for equal keys only by carrying the index.
        return ranked.enumerated().sorted { lhs, rhs in
            if lhs.element.tier != rhs.element.tier {
                return lhs.element.tier < rhs.element.tier
            }
            if lhs.element.reading.weight != rhs.element.reading.weight {
                return lhs.element.reading.weight > rhs.element.reading.weight
            }
            return lhs.offset < rhs.offset
        }.map(\.element.reading)
    }

    func phraseReadings(
        forTexts texts: Set<String>
    ) throws -> [String: [String]] {
        var readings = try dictionary.phraseReadings(forTexts: texts)
        // The user's own phrase is how they actually type the text, so it
        // outranks the dictionary's entry for the same text.
        for text in texts {
            if let own = userPhraseReadings[text] {
                readings[text] = own
            }
        }
        return readings
    }

    private static func sum(_ values: Int64...) -> Int64 {
        values.reduce(0) { total, value in
            let (sum, overflow) = total.addingReportingOverflow(max(0, value))
            return overflow ? Int64.max : sum
        }
    }

    private static func isPreferred(
        _ lhs: UserPhraseRecord,
        over rhs: UserPhraseRecord
    ) -> Bool {
        if lhs.pinned != rhs.pinned {
            return lhs.pinned
        }
        if lhs.selectionCount != rhs.selectionCount {
            return lhs.selectionCount > rhs.selectionCount
        }
        let lhsUsed = lhs.lastUsedAt ?? lhs.createdAt
        let rhsUsed = rhs.lastUsedAt ?? rhs.createdAt
        if lhsUsed != rhsUsed {
            return lhsUsed > rhsUsed
        }
        return lhs.phraseID < rhs.phraseID
    }
}
