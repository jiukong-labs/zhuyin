import Darwin
import Foundation
import SQLite3

struct DictionaryBuildSummary {
    let outputURL: URL
    let statistics: CNS11643Statistics
    let characterStatistics: JiukongCharacterStatistics
    let generalRepertoireAdditionCount: Int
    let phraseStatistics: JiukongPhraseStatistics
    let idiomStatistics: JiukongPhraseStatistics
    let revisedDictionaryStatistics: JiukongPhraseStatistics
    let frequencyTierStatistics: JiukongFrequencyTierStatistics
    let phraseAttestationStatistics: JiukongPhraseAttestationStatistics
    let defaultRankingStatistics: JiukongDefaultRankingStatistics
}

struct JiukongCharacterEntry: Equatable {
    let character: String
    let pronunciation: String
}

struct JiukongCharacterStatistics: Equatable {
    let entryCount: Int
    let uniqueCharacterCount: Int

    static let empty = JiukongCharacterStatistics(
        entryCount: 0,
        uniqueCharacterCount: 0
    )
}

struct JiukongCharacterDataset {
    let entries: [JiukongCharacterEntry]
    let statistics: JiukongCharacterStatistics

    static let empty = JiukongCharacterDataset(
        entries: [],
        statistics: .empty
    )
}

enum JiukongCharacterParserError: LocalizedError, Equatable {
    case invalidTextEncoding(file: String)
    case malformedLine(line: Int)
    case invalidEntry(line: Int, reason: String)
    case duplicateEntry(line: Int, character: String)
    case emptyDataset

    var errorDescription: String? {
        switch self {
        case let .invalidTextEncoding(file):
            return "The Jiukong character source is not valid UTF-8: \(file)"
        case let .malformedLine(line):
            return "Malformed Jiukong character TSV row at line \(line)."
        case let .invalidEntry(line, reason):
            return "Invalid Jiukong character reading at line \(line): \(reason)"
        case let .duplicateEntry(line, character):
            return "Duplicate Jiukong character reading at line \(line): \(character)"
        case .emptyDataset:
            return "The Jiukong character source produced an empty supplement."
        }
    }
}

enum JiukongCharacterParser {
    private struct Identity: Hashable {
        let character: String
        let pronunciation: String
    }

    static func parse(sourceURL: URL) throws -> JiukongCharacterDataset {
        guard let source = try? String(contentsOf: sourceURL, encoding: .utf8) else {
            throw JiukongCharacterParserError.invalidTextEncoding(
                file: sourceURL.lastPathComponent
            )
        }

        var entries: [JiukongCharacterEntry] = []
        var identities: Set<Identity> = []
        let lines = source.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.last == "\r" ? rawLine.dropLast() : rawLine[...]
            if line.isEmpty || line.first == "#" {
                continue
            }

            let fields = line.split(
                separator: "\t",
                omittingEmptySubsequences: false
            )
            guard fields.count == 2 else {
                throw JiukongCharacterParserError.malformedLine(line: lineNumber)
            }

            let character = String(fields[0])
                .precomposedStringWithCanonicalMapping
            let pronunciation = String(fields[1])
                .precomposedStringWithCanonicalMapping
            guard character.count == 1 else {
                throw JiukongCharacterParserError.invalidEntry(
                    line: lineNumber,
                    reason: "the text must contain exactly one character"
                )
            }
            guard CanonicalBopomofoReading.isValid(pronunciation) else {
                throw JiukongCharacterParserError.invalidEntry(
                    line: lineNumber,
                    reason: "the reading is not canonical Bopomofo"
                )
            }

            let identity = Identity(
                character: character,
                pronunciation: pronunciation
            )
            guard identities.insert(identity).inserted else {
                throw JiukongCharacterParserError.duplicateEntry(
                    line: lineNumber,
                    character: character
                )
            }
            entries.append(
                JiukongCharacterEntry(
                    character: character,
                    pronunciation: pronunciation
                )
            )
        }

        guard !entries.isEmpty else {
            throw JiukongCharacterParserError.emptyDataset
        }
        return JiukongCharacterDataset(
            entries: entries,
            statistics: JiukongCharacterStatistics(
                entryCount: entries.count,
                uniqueCharacterCount: Set(entries.map(\.character)).count
            )
        )
    }
}

enum JiukongCharacterMergerError: LocalizedError, Equatable {
    case characterMissingFromCNS(String)
    case readingAlreadyExists(character: String, pronunciation: String)

    var errorDescription: String? {
        switch self {
        case let .characterMissingFromCNS(character):
            return "Supplemental Jiukong character is missing from CNS11643: \(character)"
        case let .readingAlreadyExists(character, pronunciation):
            return "Supplemental Jiukong reading already exists in CNS11643: \(character) \(pronunciation)"
        }
    }
}

enum JiukongCharacterMerger {
    private struct Identity: Hashable {
        let character: String
        let pronunciation: String
    }

    static func merge(
        _ supplement: JiukongCharacterDataset,
        into dataset: CNS11643Dataset
    ) throws -> CNS11643Dataset {
        guard !supplement.entries.isEmpty else {
            return dataset
        }

        let entriesByCharacter = Dictionary(
            grouping: dataset.entries,
            by: \.character
        )
        var identities = Set(dataset.entries.map {
            Identity(
                character: $0.character,
                pronunciation: $0.pronunciation
            )
        })
        var entries = dataset.entries

        for supplementalEntry in supplement.entries {
            guard let representative = entriesByCharacter[
                supplementalEntry.character
            ]?.min(by: { $0.sourceOrder < $1.sourceOrder }) else {
                throw JiukongCharacterMergerError.characterMissingFromCNS(
                    supplementalEntry.character
                )
            }
            let identity = Identity(
                character: supplementalEntry.character,
                pronunciation: supplementalEntry.pronunciation
            )
            guard identities.insert(identity).inserted else {
                throw JiukongCharacterMergerError.readingAlreadyExists(
                    character: supplementalEntry.character,
                    pronunciation: supplementalEntry.pronunciation
                )
            }
            entries.append(
                DictionarySourceEntry(
                    pronunciation: supplementalEntry.pronunciation,
                    character: supplementalEntry.character,
                    cnsCode: representative.cnsCode,
                    sourceOrder: representative.sourceOrder
                )
            )
        }

        let pronunciationsByCharacter = Dictionary(
            grouping: entries,
            by: \.character
        )
        return CNS11643Dataset(
            entries: entries,
            statistics: CNS11643Statistics(
                phoneticRowCount: dataset.statistics.phoneticRowCount,
                uniqueCNSCodeCount: dataset.statistics.uniqueCNSCodeCount,
                excludedPrivateUseRowCount: dataset.statistics.excludedPrivateUseRowCount,
                duplicateEntryCount: dataset.statistics.duplicateEntryCount,
                dictionaryEntryCount: entries.count,
                uniqueCharacterCount: pronunciationsByCharacter.count,
                pronunciationCount: Set(entries.map(\.pronunciation)).count,
                multiPronunciationCharacterCount: pronunciationsByCharacter.values
                    .filter { Set($0.map(\.pronunciation)).count > 1 }
                    .count
            )
        )
    }
}

/// One reviewed CNS plane 3+ character that Jiukong offers without the
/// rare-character setting. See `Data/JiukongCharacters/README.md`.
struct JiukongGeneralRepertoireEntry: Equatable {
    let character: String
    let note: String
}

enum JiukongGeneralRepertoireParserError: LocalizedError, Equatable {
    case invalidTextEncoding(file: String)
    case malformedLine(line: Int)
    case invalidEntry(line: Int, reason: String)
    case duplicateEntry(line: Int, character: String)
    case emptyDataset

    var errorDescription: String? {
        switch self {
        case let .invalidTextEncoding(file):
            return "The Jiukong general-repertoire source is not valid UTF-8: \(file)"
        case let .malformedLine(line):
            return "Malformed Jiukong general-repertoire TSV row at line \(line)."
        case let .invalidEntry(line, reason):
            return "Invalid Jiukong general-repertoire entry at line \(line): \(reason)"
        case let .duplicateEntry(line, character):
            return "Duplicate Jiukong general-repertoire entry at line \(line): \(character)"
        case .emptyDataset:
            return "The Jiukong general-repertoire source produced an empty addition set."
        }
    }
}

enum JiukongGeneralRepertoireParser {
    static func parse(sourceURL: URL) throws -> [JiukongGeneralRepertoireEntry] {
        guard let source = try? String(contentsOf: sourceURL, encoding: .utf8) else {
            throw JiukongGeneralRepertoireParserError.invalidTextEncoding(
                file: sourceURL.lastPathComponent
            )
        }

        var entries: [JiukongGeneralRepertoireEntry] = []
        var characters: Set<String> = []
        let lines = source.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.last == "\r" ? rawLine.dropLast() : rawLine[...]
            if line.isEmpty || line.first == "#" {
                continue
            }

            let fields = line.split(
                separator: "\t",
                omittingEmptySubsequences: false
            )
            guard fields.count == 2 else {
                throw JiukongGeneralRepertoireParserError.malformedLine(
                    line: lineNumber
                )
            }

            let character = String(fields[0])
                .precomposedStringWithCanonicalMapping
            let note = String(fields[1])
                .trimmingCharacters(in: .whitespaces)
            guard character.count == 1 else {
                throw JiukongGeneralRepertoireParserError.invalidEntry(
                    line: lineNumber,
                    reason: "the text must contain exactly one character"
                )
            }
            guard !note.isEmpty else {
                throw JiukongGeneralRepertoireParserError.invalidEntry(
                    line: lineNumber,
                    reason: "every addition needs a review note"
                )
            }
            guard characters.insert(character).inserted else {
                throw JiukongGeneralRepertoireParserError.duplicateEntry(
                    line: lineNumber,
                    character: character
                )
            }
            entries.append(
                JiukongGeneralRepertoireEntry(character: character, note: note)
            )
        }

        guard !entries.isEmpty else {
            throw JiukongGeneralRepertoireParserError.emptyDataset
        }
        return entries
    }
}

enum JiukongGeneralRepertoireResolverError: LocalizedError, Equatable {
    case characterMissingFromDictionary(String)
    case alreadyInGeneralRepertoire(String)

    var errorDescription: String? {
        switch self {
        case let .characterMissingFromDictionary(character):
            return "General-repertoire addition is not a dictionary character: \(character)"
        case let .alreadyInGeneralRepertoire(character):
            return "General-repertoire addition is already a CNS plane 1/2 character: \(character)"
        }
    }
}

enum JiukongGeneralRepertoireResolver {
    /// Verifies each addition against the merged dictionary so a typo or a
    /// redundant row fails the build instead of silently doing nothing.
    static func resolve(
        _ entries: [JiukongGeneralRepertoireEntry],
        validatingAgainst dataset: CNS11643Dataset
    ) throws -> [String] {
        guard !entries.isEmpty else {
            return []
        }

        let planesByCharacter = Dictionary(
            grouping: dataset.entries,
            by: \.character
        ).mapValues { sourceEntries in
            Set(sourceEntries.map { sourceEntry in
                Int(sourceEntry.cnsCode.prefix(while: { $0 != "-" })) ?? 0
            })
        }
        return try entries.map { entry in
            guard let planes = planesByCharacter[entry.character] else {
                throw JiukongGeneralRepertoireResolverError
                    .characterMissingFromDictionary(entry.character)
            }
            guard !planes.isSubset(
                of: Set(DictionaryCharacter.generalCandidatePlanes)
            ) else {
                throw JiukongGeneralRepertoireResolverError
                    .alreadyInGeneralRepertoire(entry.character)
            }
            return entry.character
        }
    }
}

struct JiukongFrequencyTierStatistics: Equatable {
    let commonCharacterCount: Int
    let semiCommonCharacterCount: Int
    let heteronymOverrideCount: Int

    static let empty = JiukongFrequencyTierStatistics(
        commonCharacterCount: 0,
        semiCommonCharacterCount: 0,
        heteronymOverrideCount: 0
    )
}

/// Coarse, three-tier candidate usage score: 0 (common), 1 (semi-common), or
/// the implicit default of 2 (everything else) for a character absent from
/// both tables. Sourced from the Ministry of Education's officially
/// promulgated 常用國字標準字體表 (4,808 characters) and 次常用國字標準字體表
/// (6,343 characters) — government standard tables, not a private corpus or
/// another input method's lexicon. See `Data/MOEStandardCharacterTables/README.md`.
enum MOEFrequencyTierParserError: LocalizedError, Equatable {
    case invalidTextEncoding(file: String)
    case invalidEntry(file: String, line: Int, reason: String)
    case duplicateCharacter(file: String, line: Int, character: String)
    case characterListedInBothTiers(String)
    case emptyDataset(file: String)

    var errorDescription: String? {
        switch self {
        case let .invalidTextEncoding(file):
            return "The MOE frequency tier source is not valid UTF-8: \(file)"
        case let .invalidEntry(file, line, reason):
            return "Invalid MOE frequency tier entry in \(file):\(line): \(reason)"
        case let .duplicateCharacter(file, line, character):
            return "Duplicate character in \(file):\(line): \(character)"
        case let .characterListedInBothTiers(character):
            return "Character is listed in both MOE frequency tables: \(character)"
        case let .emptyDataset(file):
            return "The MOE frequency tier source produced an empty list: \(file)"
        }
    }
}

enum MOEFrequencyTierParser {
    /// Parses a plain-text MOE standard character table: one Han character
    /// per non-comment, non-blank line, UTF-8 encoded.
    static func parseCharacterList(sourceURL: URL) throws -> [String] {
        guard let source = try? String(contentsOf: sourceURL, encoding: .utf8) else {
            throw MOEFrequencyTierParserError.invalidTextEncoding(
                file: sourceURL.lastPathComponent
            )
        }

        var characters: [String] = []
        var seen: Set<String> = []
        let lines = source.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.last == "\r" ? rawLine.dropLast() : rawLine[...]
            if line.isEmpty || line.first == "#" {
                continue
            }

            let character = String(line).precomposedStringWithCanonicalMapping
            guard character.count == 1 else {
                throw MOEFrequencyTierParserError.invalidEntry(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber,
                    reason: "expected exactly one character"
                )
            }
            guard seen.insert(character).inserted else {
                throw MOEFrequencyTierParserError.duplicateCharacter(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber,
                    character: character
                )
            }
            characters.append(character)
        }

        guard !characters.isEmpty else {
            throw MOEFrequencyTierParserError.emptyDataset(
                file: sourceURL.lastPathComponent
            )
        }
        return characters
    }

    /// Builds a character → tier (0 = common, 1 = semi-common) map from the
    /// two disjoint MOE standard character tables. A character absent from
    /// both tables has no entry; callers treat that as tier 2.
    static func loadTiers(
        commonURL: URL,
        semiCommonURL: URL
    ) throws -> (tiers: [String: Int], statistics: JiukongFrequencyTierStatistics) {
        let common = try parseCharacterList(sourceURL: commonURL)
        let semiCommon = try parseCharacterList(sourceURL: semiCommonURL)

        var tiers: [String: Int] = [:]
        for character in common {
            tiers[character] = 0
        }
        for character in semiCommon {
            guard tiers[character] == nil else {
                throw MOEFrequencyTierParserError.characterListedInBothTiers(character)
            }
            tiers[character] = 1
        }

        return (
            tiers,
            JiukongFrequencyTierStatistics(
                commonCharacterCount: common.count,
                semiCommonCharacterCount: semiCommon.count,
                heteronymOverrideCount: 0
            )
        )
    }
}

/// A first-party, manually reviewed override for one (character, reading)
/// pair. MOE's standard tables classify a character as a whole, so they
/// cannot express that one of its readings is common while another is rare
/// (e.g. 疋 is a common character, but its ㄕㄨ reading is not). Each row is
/// verified against the pinned CNS snapshot before being added — see
/// `Data/JiukongHeteronyms/README.md`.
struct JiukongHeteronymTierEntry: Equatable {
    let character: String
    let pronunciation: String
    let tier: Int
}

enum JiukongHeteronymTierParserError: LocalizedError, Equatable {
    case invalidTextEncoding(file: String)
    case malformedLine(line: Int)
    case invalidEntry(line: Int, reason: String)
    case duplicateEntry(line: Int, character: String, pronunciation: String)
    case emptyDataset

    var errorDescription: String? {
        switch self {
        case let .invalidTextEncoding(file):
            return "The Jiukong heteronym tier source is not valid UTF-8: \(file)"
        case let .malformedLine(line):
            return "Malformed Jiukong heteronym tier TSV row at line \(line)."
        case let .invalidEntry(line, reason):
            return "Invalid Jiukong heteronym tier entry at line \(line): \(reason)"
        case let .duplicateEntry(line, character, pronunciation):
            return "Duplicate Jiukong heteronym tier entry at line \(line): \(character) \(pronunciation)"
        case .emptyDataset:
            return "The Jiukong heteronym tier source produced an empty override set."
        }
    }
}

enum JiukongHeteronymTierParser {
    private struct Identity: Hashable {
        let character: String
        let pronunciation: String
    }

    static func parse(sourceURL: URL) throws -> [JiukongHeteronymTierEntry] {
        guard let source = try? String(contentsOf: sourceURL, encoding: .utf8) else {
            throw JiukongHeteronymTierParserError.invalidTextEncoding(
                file: sourceURL.lastPathComponent
            )
        }

        var entries: [JiukongHeteronymTierEntry] = []
        var identities: Set<Identity> = []
        let lines = source.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.last == "\r" ? rawLine.dropLast() : rawLine[...]
            if line.isEmpty || line.first == "#" {
                continue
            }

            let fields = line.split(
                separator: "\t",
                omittingEmptySubsequences: false
            )
            guard fields.count == 3 else {
                throw JiukongHeteronymTierParserError.malformedLine(line: lineNumber)
            }

            let character = String(fields[0]).precomposedStringWithCanonicalMapping
            let pronunciation = String(fields[1]).precomposedStringWithCanonicalMapping
            guard character.count == 1 else {
                throw JiukongHeteronymTierParserError.invalidEntry(
                    line: lineNumber,
                    reason: "the text must contain exactly one character"
                )
            }
            guard CanonicalBopomofoReading.isValid(pronunciation) else {
                throw JiukongHeteronymTierParserError.invalidEntry(
                    line: lineNumber,
                    reason: "the reading is not canonical Bopomofo"
                )
            }
            guard let tier = Int(fields[2]), (0 ... 2).contains(tier) else {
                throw JiukongHeteronymTierParserError.invalidEntry(
                    line: lineNumber,
                    reason: "the tier must be 0, 1, or 2"
                )
            }

            let identity = Identity(character: character, pronunciation: pronunciation)
            guard identities.insert(identity).inserted else {
                throw JiukongHeteronymTierParserError.duplicateEntry(
                    line: lineNumber,
                    character: character,
                    pronunciation: pronunciation
                )
            }
            entries.append(
                JiukongHeteronymTierEntry(
                    character: character,
                    pronunciation: pronunciation,
                    tier: tier
                )
            )
        }

        guard !entries.isEmpty else {
            throw JiukongHeteronymTierParserError.emptyDataset
        }
        return entries
    }
}

enum FrequencyTierResolverError: LocalizedError, Equatable {
    case overrideNotFoundInDictionary(character: String, pronunciation: String)

    var errorDescription: String? {
        switch self {
        case let .overrideNotFoundInDictionary(character, pronunciation):
            return "Heteronym tier override does not match any dictionary entry: \(character) \(pronunciation)"
        }
    }
}

/// Resolves the final per-entry usage tier: a manually reviewed heteronym
/// override always wins; otherwise a character falls back to its MOE
/// standard-table tier, or 2 if it appears in neither table.
struct FrequencyTierResolver {
    private struct Key: Hashable {
        let character: String
        let pronunciation: String
    }

    private let characterTiers: [String: Int]
    private let overrides: [Key: Int]
    let statistics: JiukongFrequencyTierStatistics

    static let empty = FrequencyTierResolver(
        characterTiers: [:],
        overrides: [:],
        statistics: .empty
    )

    private init(
        characterTiers: [String: Int],
        overrides: [Key: Int],
        statistics: JiukongFrequencyTierStatistics
    ) {
        self.characterTiers = characterTiers
        self.overrides = overrides
        self.statistics = statistics
    }

    static func make(
        characterTiers: [String: Int],
        characterTierStatistics: JiukongFrequencyTierStatistics,
        heteronymOverrides: [JiukongHeteronymTierEntry],
        validatingAgainst dataset: CNS11643Dataset
    ) throws -> FrequencyTierResolver {
        guard !heteronymOverrides.isEmpty else {
            return FrequencyTierResolver(
                characterTiers: characterTiers,
                overrides: [:],
                statistics: characterTierStatistics
            )
        }

        let knownPairs = Set(dataset.entries.map {
            Key(character: $0.character, pronunciation: $0.pronunciation)
        })
        var overrides: [Key: Int] = [:]
        for override in heteronymOverrides {
            let key = Key(
                character: override.character,
                pronunciation: override.pronunciation
            )
            guard knownPairs.contains(key) else {
                throw FrequencyTierResolverError.overrideNotFoundInDictionary(
                    character: override.character,
                    pronunciation: override.pronunciation
                )
            }
            overrides[key] = override.tier
        }

        return FrequencyTierResolver(
            characterTiers: characterTiers,
            overrides: overrides,
            statistics: JiukongFrequencyTierStatistics(
                commonCharacterCount: characterTierStatistics.commonCharacterCount,
                semiCommonCharacterCount: characterTierStatistics.semiCommonCharacterCount,
                heteronymOverrideCount: overrides.count
            )
        )
    }

    func tier(character: String, pronunciation: String) -> Int {
        if let override = overrides[Key(character: character, pronunciation: pronunciation)] {
            return override
        }
        return characterTiers[character] ?? 2
    }
}

struct JiukongPhraseEntry: Equatable {
    let phrase: String
    let pronunciationSequence: [String]
    let pronunciationKey: String
    let sourceOrder: Int64
    let outputPattern: PhraseOutputPattern

    init(
        phrase: String,
        pronunciationSequence: [String],
        pronunciationKey: String,
        sourceOrder: Int64,
        outputPattern: PhraseOutputPattern? = nil
    ) {
        self.phrase = phrase
        self.pronunciationSequence = pronunciationSequence
        self.pronunciationKey = pronunciationKey
        self.sourceOrder = sourceOrder
        self.outputPattern = outputPattern
            ?? PhraseOutputPattern.inferred(
                from: phrase,
                readingCount: pronunciationSequence.count
            )!
    }
}

struct JiukongPhraseStatistics: Equatable {
    let entryCount: Int
    let uniquePhraseCount: Int
    let pronunciationSequenceCount: Int

    static let empty = JiukongPhraseStatistics(
        entryCount: 0,
        uniquePhraseCount: 0,
        pronunciationSequenceCount: 0
    )
}

struct JiukongPhraseDataset {
    let entries: [JiukongPhraseEntry]
    let statistics: JiukongPhraseStatistics

    static let empty = JiukongPhraseDataset(
        entries: [],
        statistics: .empty
    )
}

struct JiukongPhraseAttestationStatistics: Equatable {
    let distinctCharacterReadingCount: Int
    let totalCharacterReadingCount: Int64

    static let empty = JiukongPhraseAttestationStatistics(
        distinctCharacterReadingCount: 0,
        totalCharacterReadingCount: 0
    )
}

/// Counts character-reading pairs only in Jiukong's manually maintained
/// first-party phrase lexicon. Government-sourced phrase datasets are never
/// included, so candidate ranking does not derive a frequency signal from an
/// outside dictionary or corpus.
struct FirstPartyPhraseAttestationResolver {
    private struct Key: Hashable {
        let character: String
        let pronunciation: String
    }

    private let counts: [Key: Int64]
    let statistics: JiukongPhraseAttestationStatistics

    static let empty = FirstPartyPhraseAttestationResolver(
        phraseDataset: .empty
    )

    init(phraseDataset: JiukongPhraseDataset) {
        var counts: [Key: Int64] = [:]
        var totalCharacterReadingCount: Int64 = 0
        for entry in phraseDataset.entries {
            var readingIndex = 0
            for (character, marker) in zip(
                entry.phrase, entry.outputPattern.markers
            ) where marker == PhraseOutputPattern.readingMarker {
                let pronunciation = entry.pronunciationSequence[readingIndex]
                readingIndex += 1
                let key = Key(
                    character: String(character),
                    pronunciation: pronunciation
                )
                counts[key, default: 0] += 1
                totalCharacterReadingCount += 1
            }
        }
        self.counts = counts
        statistics = JiukongPhraseAttestationStatistics(
            distinctCharacterReadingCount: counts.count,
            totalCharacterReadingCount: totalCharacterReadingCount
        )
    }

    func count(character: String, pronunciation: String) -> Int64 {
        counts[
            Key(character: character, pronunciation: pronunciation),
            default: 0
        ]
    }
}

struct JiukongDefaultRankingStatistics: Equatable {
    let characterEntryCount: Int
    let phraseEntryCount: Int
    let characterSelectionCount: Int64
    let phraseSelectionCount: Int64

    static let empty = JiukongDefaultRankingStatistics(
        characterEntryCount: 0,
        phraseEntryCount: 0,
        characterSelectionCount: 0,
        phraseSelectionCount: 0
    )
}

enum JiukongDefaultRankingError: LocalizedError, Equatable {
    case invalidTextEncoding(file: String)
    case malformedLine(file: String, line: Int)
    case invalidEntry(file: String, line: Int, reason: String)
    case duplicateEntry(file: String, line: Int)
    case entryNotFound(file: String, line: Int)

    var errorDescription: String? {
        switch self {
        case let .invalidTextEncoding(file):
            return "The Jiukong default-ranking source is not valid UTF-8: \(file)"
        case let .malformedLine(file, line):
            return "Malformed Jiukong default-ranking row at \(file):\(line)."
        case let .invalidEntry(file, line, reason):
            return "Invalid Jiukong default-ranking row at \(file):\(line): \(reason)"
        case let .duplicateEntry(file, line):
            return "Duplicate Jiukong default-ranking row at \(file):\(line)."
        case let .entryNotFound(file, line):
            return "Jiukong default-ranking row at \(file):\(line) is absent from the built dictionary."
        }
    }
}

/// First-party selection counts captured from Jiukong's own use.
/// They are a timeless built-in prior, not mutable user data: runtime learning
/// remains separate and can immediately override the baseline by recency or a
/// pin. Every row must resolve to an entry already accepted by this build, so
/// this data can never introduce a new character reading or phrase.
struct JiukongDefaultRankingResolver {
    private struct CharacterKey: Hashable {
        let character: String
        let pronunciation: String
    }

    private struct PhraseKey: Hashable {
        let phrase: String
        let pronunciationKey: String
    }

    private let characterCounts: [CharacterKey: Int64]
    private let phraseCounts: [PhraseKey: Int64]
    let statistics: JiukongDefaultRankingStatistics

    static let empty = JiukongDefaultRankingResolver(
        characterCounts: [:],
        phraseCounts: [:]
    )

    static func make(
        characterSourceURL: URL?,
        phraseSourceURL: URL?,
        characterDataset: CNS11643Dataset,
        phraseDataset: JiukongPhraseDataset
    ) throws -> JiukongDefaultRankingResolver {
        let knownCharacters = Set(characterDataset.entries.map {
            CharacterKey(
                character: $0.character,
                pronunciation: $0.pronunciation
            )
        })
        let knownPhrases = Set(phraseDataset.entries.map {
            PhraseKey(
                phrase: $0.phrase,
                pronunciationKey: $0.pronunciationKey
            )
        })

        let characterCounts = try parseCharacters(
            sourceURL: characterSourceURL,
            knownEntries: knownCharacters
        )
        let phraseCounts = try parsePhrases(
            sourceURL: phraseSourceURL,
            knownEntries: knownPhrases
        )
        return JiukongDefaultRankingResolver(
            characterCounts: characterCounts,
            phraseCounts: phraseCounts
        )
    }

    private init(
        characterCounts: [CharacterKey: Int64],
        phraseCounts: [PhraseKey: Int64]
    ) {
        self.characterCounts = characterCounts
        self.phraseCounts = phraseCounts
        statistics = JiukongDefaultRankingStatistics(
            characterEntryCount: characterCounts.count,
            phraseEntryCount: phraseCounts.count,
            characterSelectionCount: characterCounts.values.reduce(0, +),
            phraseSelectionCount: phraseCounts.values.reduce(0, +)
        )
    }

    func count(character: String, pronunciation: String) -> Int64 {
        characterCounts[
            CharacterKey(
                character: character,
                pronunciation: pronunciation
            ),
            default: 0
        ]
    }

    func count(phrase: String, pronunciationKey: String) -> Int64 {
        phraseCounts[
            PhraseKey(phrase: phrase, pronunciationKey: pronunciationKey),
            default: 0
        ]
    }

    private static func parseCharacters(
        sourceURL: URL?,
        knownEntries: Set<CharacterKey>
    ) throws -> [CharacterKey: Int64] {
        guard let sourceURL else { return [:] }
        var result: [CharacterKey: Int64] = [:]
        try forEachRow(in: sourceURL) { fields, lineNumber in
            guard fields.count == 3 else {
                throw JiukongDefaultRankingError.malformedLine(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber
                )
            }
            let character = fields[0].precomposedStringWithCanonicalMapping
            let pronunciation = fields[1]
                .precomposedStringWithCanonicalMapping
            guard character.count == 1,
                  CanonicalBopomofoReading.isValid(pronunciation),
                  let count = positiveCount(fields[2]) else {
                throw JiukongDefaultRankingError.invalidEntry(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber,
                    reason: "expected one character, one canonical reading, and a positive count"
                )
            }
            let key = CharacterKey(
                character: character,
                pronunciation: pronunciation
            )
            guard knownEntries.contains(key) else {
                throw JiukongDefaultRankingError.entryNotFound(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber
                )
            }
            guard result.updateValue(count, forKey: key) == nil else {
                throw JiukongDefaultRankingError.duplicateEntry(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber
                )
            }
        }
        return result
    }

    private static func parsePhrases(
        sourceURL: URL?,
        knownEntries: Set<PhraseKey>
    ) throws -> [PhraseKey: Int64] {
        guard let sourceURL else { return [:] }
        var result: [PhraseKey: Int64] = [:]
        try forEachRow(in: sourceURL) { fields, lineNumber in
            guard fields.count == 3 else {
                throw JiukongDefaultRankingError.malformedLine(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber
                )
            }
            let phrase = fields[0].precomposedStringWithCanonicalMapping
            let readings = fields[1].split(separator: " ").map {
                String($0).precomposedStringWithCanonicalMapping
            }
            guard let pattern = PhraseOutputPattern.inferred(
                      from: phrase,
                      readingCount: readings.count
                  ),
                  pattern.validates(text: phrase, readingCount: readings.count),
                  readings.allSatisfy(CanonicalBopomofoReading.isValid),
                  let pronunciationKey = DictionaryPronunciationSequenceKey
                    .encode(readings),
                  let count = positiveCount(fields[2]) else {
                throw JiukongDefaultRankingError.invalidEntry(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber,
                    reason: "expected a valid phrase, matching canonical readings, and a positive count"
                )
            }
            let key = PhraseKey(
                phrase: phrase,
                pronunciationKey: pronunciationKey
            )
            guard knownEntries.contains(key) else {
                throw JiukongDefaultRankingError.entryNotFound(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber
                )
            }
            guard result.updateValue(count, forKey: key) == nil else {
                throw JiukongDefaultRankingError.duplicateEntry(
                    file: sourceURL.lastPathComponent,
                    line: lineNumber
                )
            }
        }
        return result
    }

    private static func forEachRow(
        in sourceURL: URL,
        _ body: ([String], Int) throws -> Void
    ) throws {
        guard let source = try? String(
            contentsOf: sourceURL,
            encoding: .utf8
        ) else {
            throw JiukongDefaultRankingError.invalidTextEncoding(
                file: sourceURL.lastPathComponent
            )
        }
        for (offset, rawLine) in source.split(
            separator: "\n",
            omittingEmptySubsequences: false
        ).enumerated() {
            let line = rawLine.last == "\r" ? rawLine.dropLast() : rawLine[...]
            guard !line.isEmpty, line.first != "#" else { continue }
            try body(
                line.split(
                    separator: "\t",
                    omittingEmptySubsequences: false
                ).map(String.init),
                offset + 1
            )
        }
    }

    private static func positiveCount(_ value: String) -> Int64? {
        guard let count = Int64(value), count > 0 else { return nil }
        return count
    }
}

enum JiukongPhraseParserError: LocalizedError, Equatable {
    case invalidTextEncoding(file: String)
    case malformedLine(line: Int)
    case invalidPhrase(line: Int, reason: String)
    case duplicateEntry(line: Int, phrase: String)
    case emptyDataset

    var errorDescription: String? {
        switch self {
        case let .invalidTextEncoding(file):
            return "The Jiukong phrase source is not valid UTF-8: \(file)"
        case let .malformedLine(line):
            return "Malformed Jiukong phrase TSV row at line \(line)."
        case let .invalidPhrase(line, reason):
            return "Invalid Jiukong phrase at line \(line): \(reason)"
        case let .duplicateEntry(line, phrase):
            return "Duplicate Jiukong phrase entry at line \(line): \(phrase)"
        case .emptyDataset:
            return "The Jiukong phrase source produced an empty lexicon."
        }
    }
}

enum JiukongPhraseParser {
    private struct Identity: Hashable {
        let phrase: String
        let pronunciationKey: String
    }

    static func parse(sourceURL: URL) throws -> JiukongPhraseDataset {
        guard let source = try? String(contentsOf: sourceURL, encoding: .utf8) else {
            throw JiukongPhraseParserError.invalidTextEncoding(
                file: sourceURL.lastPathComponent
            )
        }

        var entries: [JiukongPhraseEntry] = []
        var identities: Set<Identity> = []
        let lines = source.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.last == "\r" ? rawLine.dropLast() : rawLine[...]
            if line.isEmpty || line.first == "#" {
                continue
            }

            let fields = line.split(
                separator: "\t",
                omittingEmptySubsequences: false
            )
            guard fields.count == 2 || fields.count == 3 else {
                throw JiukongPhraseParserError.malformedLine(line: lineNumber)
            }

            let phrase = String(fields[0]).precomposedStringWithCanonicalMapping
            let readings = fields[1].split(
                separator: " ",
                omittingEmptySubsequences: true
            ).map {
                String($0).precomposedStringWithCanonicalMapping
            }
            let outputPattern: PhraseOutputPattern?
            if fields.count == 3 {
                outputPattern = PhraseOutputPattern(rawValue: String(fields[2]))
            } else {
                outputPattern = PhraseOutputPattern.allReadings(
                    count: phrase.count
                )
            }
            guard !phrase.isEmpty else {
                throw JiukongPhraseParserError.invalidPhrase(
                    line: lineNumber,
                    reason: "the phrase is empty"
                )
            }
            guard let outputPattern,
                  outputPattern.validates(
                      text: phrase,
                      readingCount: readings.count
                  ),
                  readings.count >= (outputPattern.containsPunctuation ? 1 : 2)
            else {
                throw JiukongPhraseParserError.invalidPhrase(
                    line: lineNumber,
                    reason: "the phrase text, readings, and output pattern do not match"
                )
            }
            guard readings.allSatisfy(CanonicalBopomofoReading.isValid) else {
                throw JiukongPhraseParserError.invalidPhrase(
                    line: lineNumber,
                    reason: "a reading is not canonical Bopomofo"
                )
            }
            guard let pronunciationKey = DictionaryPronunciationSequenceKey.encode(
                readings
            ) else {
                throw JiukongPhraseParserError.invalidPhrase(
                    line: lineNumber,
                    reason: "the phrase must contain 2 through 64 readings"
                )
            }

            let identity = Identity(
                phrase: phrase,
                pronunciationKey: pronunciationKey
            )
            guard identities.insert(identity).inserted else {
                throw JiukongPhraseParserError.duplicateEntry(
                    line: lineNumber,
                    phrase: phrase
                )
            }

            entries.append(
                JiukongPhraseEntry(
                    phrase: phrase,
                    pronunciationSequence: readings,
                    pronunciationKey: pronunciationKey,
                    sourceOrder: Int64(entries.count),
                    outputPattern: outputPattern
                )
            )
        }

        guard !entries.isEmpty else {
            throw JiukongPhraseParserError.emptyDataset
        }
        return JiukongPhraseDataset(
            entries: entries,
            statistics: JiukongPhraseStatistics(
                entryCount: entries.count,
                uniquePhraseCount: Set(entries.map(\.phrase)).count,
                pronunciationSequenceCount: Set(
                    entries.map(\.pronunciationKey)
                ).count
            )
        )
    }
}

enum JiukongPhraseMergeError: LocalizedError, Equatable {
    case duplicateAcrossSources(phrase: String)

    var errorDescription: String? {
        switch self {
        case let .duplicateAcrossSources(phrase):
            return "Phrase \"\(phrase)\" is present with the same reading in both the first-party phrase lexicon and the government-sourced idiom lexicon."
        }
    }
}

extension JiukongPhraseDataset {
    /// Combines the first-party phrase lexicon with a second,
    /// government-sourced phrase dataset (e.g. `Data/MOEIdioms/idioms.tsv`)
    /// for storage in the same `phrase_entries` table; the runtime does not
    /// distinguish a phrase's origin at lookup time. Government-sourced
    /// entries are renumbered to continue `sourceOrder` after the
    /// first-party entries, so each file's own internal order remains the
    /// deterministic tie-break within its source, and first-party entries
    /// keep winning ties against a same-reading duplicate that slips into
    /// the second source.
    static func merged(
        firstParty: JiukongPhraseDataset,
        governmentSourced: JiukongPhraseDataset
    ) throws -> JiukongPhraseDataset {
        guard !governmentSourced.entries.isEmpty else {
            return firstParty
        }

        var identities = Set(
            firstParty.entries.map { $0.phrase + "\u{1F}" + $0.pronunciationKey }
        )
        var mergedEntries = firstParty.entries
        for entry in governmentSourced.entries {
            let identity = entry.phrase + "\u{1F}" + entry.pronunciationKey
            guard identities.insert(identity).inserted else {
                throw JiukongPhraseMergeError.duplicateAcrossSources(
                    phrase: entry.phrase
                )
            }
            mergedEntries.append(
                JiukongPhraseEntry(
                    phrase: entry.phrase,
                    pronunciationSequence: entry.pronunciationSequence,
                    pronunciationKey: entry.pronunciationKey,
                    sourceOrder: Int64(mergedEntries.count),
                    outputPattern: entry.outputPattern
                )
            )
        }

        return JiukongPhraseDataset(
            entries: mergedEntries,
            statistics: JiukongPhraseStatistics(
                entryCount: mergedEntries.count,
                uniquePhraseCount: Set(mergedEntries.map(\.phrase)).count,
                pronunciationSequenceCount: Set(
                    mergedEntries.map(\.pronunciationKey)
                ).count
            )
        )
    }
}

enum DictionaryDatabaseBuilderError: LocalizedError {
    case integrityCheckFailed(String)
    case unsafeOutput(path: String, reason: String)
    case outputReplacementFailed(path: String, message: String)

    var errorDescription: String? {
        switch self {
        case let .integrityCheckFailed(message):
            return "Generated dictionary failed SQLite integrity_check: \(message)"
        case let .unsafeOutput(path, reason):
            return "Refusing unsafe dictionary output at \(path): \(reason)"
        case let .outputReplacementFailed(path, message):
            return "Could not atomically replace dictionary at \(path): \(message)"
        }
    }
}

enum DictionaryDatabaseBuilder {
    static func build(
        sourceDirectory: URL,
        characterSourceURL: URL? = nil,
        phraseSourceURL: URL? = nil,
        idiomSourceURL: URL? = nil,
        revisedDictionarySourceURL: URL? = nil,
        commonCharacterTierURL: URL? = nil,
        semiCommonCharacterTierURL: URL? = nil,
        heteronymTierURL: URL? = nil,
        generalRepertoireSourceURL: URL? = nil,
        defaultCharacterRankingURL: URL? = nil,
        defaultPhraseRankingURL: URL? = nil,
        outputURL: URL
    ) throws -> DictionaryBuildSummary {
        try validateOutputURL(
            outputURL,
            sourceDirectory: sourceDirectory,
            characterSourceURL: characterSourceURL,
            generalRepertoireSourceURL: generalRepertoireSourceURL,
            phraseSourceURL: phraseSourceURL,
            idiomSourceURL: idiomSourceURL,
            revisedDictionarySourceURL: revisedDictionarySourceURL,
            defaultCharacterRankingURL: defaultCharacterRankingURL,
            defaultPhraseRankingURL: defaultPhraseRankingURL
        )
        let manifest = try CNS11643Manifest.load(from: sourceDirectory)
        let dataset = try CNS11643Parser.parse(
            sourceDirectory: sourceDirectory,
            manifest: manifest
        )
        let characterDataset: JiukongCharacterDataset
        if let characterSourceURL {
            characterDataset = try JiukongCharacterParser.parse(
                sourceURL: characterSourceURL
            )
        } else {
            characterDataset = .empty
        }
        let mergedDataset = try JiukongCharacterMerger.merge(
            characterDataset,
            into: dataset
        )
        let generalRepertoireAdditions: [String]
        if let generalRepertoireSourceURL {
            generalRepertoireAdditions = try JiukongGeneralRepertoireResolver
                .resolve(
                    JiukongGeneralRepertoireParser.parse(
                        sourceURL: generalRepertoireSourceURL
                    ),
                    validatingAgainst: mergedDataset
                )
        } else {
            generalRepertoireAdditions = []
        }

        let characterTiers: [String: Int]
        let characterTierStatistics: JiukongFrequencyTierStatistics
        if let commonCharacterTierURL, let semiCommonCharacterTierURL {
            (characterTiers, characterTierStatistics) = try MOEFrequencyTierParser.loadTiers(
                commonURL: commonCharacterTierURL,
                semiCommonURL: semiCommonCharacterTierURL
            )
        } else {
            (characterTiers, characterTierStatistics) = ([:], .empty)
        }
        let heteronymOverrides: [JiukongHeteronymTierEntry]
        if let heteronymTierURL {
            heteronymOverrides = try JiukongHeteronymTierParser.parse(
                sourceURL: heteronymTierURL
            )
        } else {
            heteronymOverrides = []
        }
        let frequencyTierResolver = try FrequencyTierResolver.make(
            characterTiers: characterTiers,
            characterTierStatistics: characterTierStatistics,
            heteronymOverrides: heteronymOverrides,
            validatingAgainst: mergedDataset
        )

        let phraseDataset: JiukongPhraseDataset
        if let phraseSourceURL {
            phraseDataset = try JiukongPhraseParser.parse(
                sourceURL: phraseSourceURL
            )
        } else {
            phraseDataset = .empty
        }
        let phraseAttestationResolver = FirstPartyPhraseAttestationResolver(
            phraseDataset: phraseDataset
        )
        let idiomDataset: JiukongPhraseDataset
        if let idiomSourceURL {
            idiomDataset = try JiukongPhraseParser.parse(
                sourceURL: idiomSourceURL
            )
        } else {
            idiomDataset = .empty
        }
        let revisedDictionaryDataset: JiukongPhraseDataset
        if let revisedDictionarySourceURL {
            revisedDictionaryDataset = try JiukongPhraseParser.parse(
                sourceURL: revisedDictionarySourceURL
            )
        } else {
            revisedDictionaryDataset = .empty
        }
        let combinedPhraseDataset = try JiukongPhraseDataset.merged(
            firstParty: JiukongPhraseDataset.merged(
                firstParty: phraseDataset,
                governmentSourced: idiomDataset
            ),
            governmentSourced: revisedDictionaryDataset
        )
        let defaultRankingResolver = try JiukongDefaultRankingResolver.make(
            characterSourceURL: defaultCharacterRankingURL,
            phraseSourceURL: defaultPhraseRankingURL,
            characterDataset: mergedDataset,
            phraseDataset: combinedPhraseDataset
        )

        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporaryURL = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".\(outputURL.lastPathComponent).\(UUID().uuidString).tmp")

        do {
            try writeDatabase(
                at: temporaryURL,
                manifest: manifest,
                dataset: mergedDataset,
                characterDataset: characterDataset,
                generalRepertoireAdditions: generalRepertoireAdditions,
                phraseDataset: combinedPhraseDataset,
                phraseStatistics: phraseDataset.statistics,
                idiomStatistics: idiomDataset.statistics,
                revisedDictionaryStatistics: revisedDictionaryDataset.statistics,
                frequencyTierResolver: frequencyTierResolver,
                phraseAttestationResolver: phraseAttestationResolver,
                defaultRankingResolver: defaultRankingResolver
            )
            guard Darwin.rename(temporaryURL.path, outputURL.path) == 0 else {
                throw DictionaryDatabaseBuilderError.outputReplacementFailed(
                    path: outputURL.path,
                    message: String(cString: strerror(errno))
                )
            }
        } catch {
            _ = Darwin.unlink(temporaryURL.path)
            throw error
        }

        return DictionaryBuildSummary(
            outputURL: outputURL,
            statistics: mergedDataset.statistics,
            characterStatistics: characterDataset.statistics,
            generalRepertoireAdditionCount: generalRepertoireAdditions.count,
            phraseStatistics: phraseDataset.statistics,
            idiomStatistics: idiomDataset.statistics,
            revisedDictionaryStatistics: revisedDictionaryDataset.statistics,
            frequencyTierStatistics: frequencyTierResolver.statistics,
            phraseAttestationStatistics: phraseAttestationResolver.statistics,
            defaultRankingStatistics: defaultRankingResolver.statistics
        )
    }

    private static func writeDatabase(
        at outputURL: URL,
        manifest: CNS11643Manifest,
        dataset: CNS11643Dataset,
        characterDataset: JiukongCharacterDataset,
        generalRepertoireAdditions: [String],
        phraseDataset: JiukongPhraseDataset,
        phraseStatistics: JiukongPhraseStatistics,
        idiomStatistics: JiukongPhraseStatistics,
        revisedDictionaryStatistics: JiukongPhraseStatistics,
        frequencyTierResolver: FrequencyTierResolver,
        phraseAttestationResolver: FirstPartyPhraseAttestationResolver,
        defaultRankingResolver: JiukongDefaultRankingResolver
    ) throws {
        let fileDescriptor = Darwin.open(
            outputURL.path,
            O_RDWR | O_CREAT | O_EXCL,
            S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH
        )
        guard fileDescriptor >= 0 else {
            throw DictionaryDatabaseBuilderError.outputReplacementFailed(
                path: outputURL.path,
                message: String(cString: strerror(errno))
            )
        }
        guard Darwin.close(fileDescriptor) == 0 else {
            throw DictionaryDatabaseBuilderError.outputReplacementFailed(
                path: outputURL.path,
                message: String(cString: strerror(errno))
            )
        }

        let database = try SQLiteDatabase(
            url: outputURL,
            flags: SQLITE_OPEN_READWRITE
                | SQLITE_OPEN_CREATE
                | SQLITE_OPEN_FULLMUTEX
        )
        try database.execute("PRAGMA page_size = 4096")
        try database.execute("PRAGMA journal_mode = OFF")
        try database.execute("PRAGMA synchronous = OFF")
        try database.execute("PRAGMA locking_mode = EXCLUSIVE")
        try database.execute("PRAGMA auto_vacuum = NONE")
        try database.execute("PRAGMA encoding = 'UTF-8'")
        try database.execute("PRAGMA application_id = \(CharacterDictionary.applicationID)")
        try database.execute("PRAGMA user_version = \(CharacterDictionary.schemaVersion)")
        try database.execute(
            """
            CREATE TABLE metadata (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            ) WITHOUT ROWID;

            CREATE TABLE dictionary_entries (
                pronunciation TEXT NOT NULL,
                character TEXT NOT NULL,
                source_order INTEGER NOT NULL CHECK(source_order >= 0),
                cns_code TEXT NOT NULL,
                usage_tier INTEGER NOT NULL CHECK(usage_tier IN (0, 1, 2)),
                first_party_phrase_count INTEGER NOT NULL
                    CHECK(first_party_phrase_count >= 0),
                default_selection_count INTEGER NOT NULL
                    CHECK(default_selection_count >= 0),
                PRIMARY KEY (pronunciation, character)
            ) WITHOUT ROWID;

            CREATE TABLE general_repertoire_additions (
                character TEXT PRIMARY KEY
            ) WITHOUT ROWID;

            CREATE TABLE phrase_entries (
                pronunciation_key TEXT NOT NULL,
                phrase TEXT NOT NULL,
                unit_pattern TEXT NOT NULL,
                source_order INTEGER NOT NULL CHECK(source_order >= 0),
                default_selection_count INTEGER NOT NULL
                    CHECK(default_selection_count >= 0),
                PRIMARY KEY (pronunciation_key, phrase)
            ) WITHOUT ROWID;
            """
        )

        try database.execute("BEGIN IMMEDIATE TRANSACTION")
        do {
            let insertEntry = try database.prepare(
                """
                INSERT INTO dictionary_entries (
                    pronunciation,
                    character,
                    source_order,
                    cns_code,
                    usage_tier,
                    first_party_phrase_count,
                    default_selection_count
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                """
            )
            for entry in dataset.entries {
                try insertEntry.bind(entry.pronunciation, at: 1)
                try insertEntry.bind(entry.character, at: 2)
                try insertEntry.bind(entry.sourceOrder, at: 3)
                try insertEntry.bind(entry.cnsCode, at: 4)
                try insertEntry.bind(
                    Int64(frequencyTierResolver.tier(
                        character: entry.character,
                        pronunciation: entry.pronunciation
                    )),
                    at: 5
                )
                try insertEntry.bind(
                    phraseAttestationResolver.count(
                        character: entry.character,
                        pronunciation: entry.pronunciation
                    ),
                    at: 6
                )
                try insertEntry.bind(
                    defaultRankingResolver.count(
                        character: entry.character,
                        pronunciation: entry.pronunciation
                    ),
                    at: 7
                )
                guard try insertEntry.step() == .done else {
                    throw SQLiteDatabaseError.operation(
                        sql: "INSERT INTO dictionary_entries",
                        message: "unexpected row result"
                    )
                }
                try insertEntry.reset()
            }

            let insertAddition = try database.prepare(
                "INSERT INTO general_repertoire_additions (character) VALUES (?)"
            )
            for character in generalRepertoireAdditions {
                try insertAddition.bind(character, at: 1)
                guard try insertAddition.step() == .done else {
                    throw SQLiteDatabaseError.operation(
                        sql: "INSERT INTO general_repertoire_additions",
                        message: "unexpected row result"
                    )
                }
                try insertAddition.reset()
            }

            let insertPhrase = try database.prepare(
                """
                INSERT INTO phrase_entries (
                    pronunciation_key,
                    phrase,
                    unit_pattern,
                    source_order,
                    default_selection_count
                ) VALUES (?, ?, ?, ?, ?)
                """
            )
            for entry in phraseDataset.entries {
                try insertPhrase.bind(entry.pronunciationKey, at: 1)
                try insertPhrase.bind(entry.phrase, at: 2)
                try insertPhrase.bind(entry.outputPattern.rawValue, at: 3)
                try insertPhrase.bind(entry.sourceOrder, at: 4)
                try insertPhrase.bind(
                    defaultRankingResolver.count(
                        phrase: entry.phrase,
                        pronunciationKey: entry.pronunciationKey
                    ),
                    at: 5
                )
                guard try insertPhrase.step() == .done else {
                    throw SQLiteDatabaseError.operation(
                        sql: "INSERT INTO phrase_entries",
                        message: "unexpected row result"
                    )
                }
                try insertPhrase.reset()
            }

            let insertMetadata = try database.prepare(
                "INSERT INTO metadata (key, value) VALUES (?, ?)"
            )
            for (key, value) in metadata(
                manifest: manifest,
                statistics: dataset.statistics,
                characterStatistics: characterDataset.statistics,
                generalRepertoireAdditionCount: generalRepertoireAdditions.count,
                phraseStatistics: phraseStatistics,
                idiomStatistics: idiomStatistics,
                revisedDictionaryStatistics: revisedDictionaryStatistics,
                frequencyTierStatistics: frequencyTierResolver.statistics,
                phraseAttestationStatistics: phraseAttestationResolver.statistics,
                defaultRankingStatistics: defaultRankingResolver.statistics
            ).sorted(by: { $0.key < $1.key }) {
                try insertMetadata.bind(key, at: 1)
                try insertMetadata.bind(value, at: 2)
                guard try insertMetadata.step() == .done else {
                    throw SQLiteDatabaseError.operation(
                        sql: "INSERT INTO metadata",
                        message: "unexpected row result"
                    )
                }
                try insertMetadata.reset()
            }

            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }

        try database.execute(
            """
            CREATE INDEX candidates_by_pronunciation
            ON dictionary_entries(pronunciation, source_order, character);

            CREATE INDEX readings_by_character
            ON dictionary_entries(character, source_order, pronunciation);

            CREATE INDEX phrases_by_pronunciation
            ON phrase_entries(pronunciation_key, source_order, phrase);
            """
        )
        try database.execute("VACUUM")

        let integrityCheck = try database.prepare("PRAGMA integrity_check")
        guard try integrityCheck.step() == .row else {
            throw DictionaryDatabaseBuilderError.integrityCheckFailed(
                "no result"
            )
        }
        let result = try integrityCheck.text(at: 0)
        guard result == "ok" else {
            throw DictionaryDatabaseBuilderError.integrityCheckFailed(result)
        }
    }

    private static func metadata(
        manifest: CNS11643Manifest,
        statistics: CNS11643Statistics,
        characterStatistics: JiukongCharacterStatistics,
        generalRepertoireAdditionCount: Int,
        phraseStatistics: JiukongPhraseStatistics,
        idiomStatistics: JiukongPhraseStatistics,
        revisedDictionaryStatistics: JiukongPhraseStatistics,
        frequencyTierStatistics: JiukongFrequencyTierStatistics,
        phraseAttestationStatistics: JiukongPhraseAttestationStatistics,
        defaultRankingStatistics: JiukongDefaultRankingStatistics
    ) -> [String: String] {
        var values: [String: String] = [
            "dataset_name": manifest.datasetName,
            "dataset_url": manifest.datasetURL,
            "excluded_private_use_rows": String(statistics.excludedPrivateUseRowCount),
            "license_name": manifest.licenseName,
            "license_url": manifest.licenseURL,
            "multi_pronunciation_characters": String(statistics.multiPronunciationCharacterCount),
            "phonetic_rows": String(statistics.phoneticRowCount),
            "pronunciations": String(statistics.pronunciationCount),
            "provider": manifest.provider,
            "retrieved_at": manifest.retrievedAt,
            "source_version": manifest.version,
            "transformation": "Joined phonetic and Unicode mappings; excluded Unicode private-use scalars; deduplicated pronunciation-character pairs; preserved source order.",
            "unique_characters": String(statistics.uniqueCharacterCount),
            "unique_cns_codes": String(statistics.uniqueCNSCodeCount),
            "dictionary_entries": String(statistics.dictionaryEntryCount),
            "duplicate_entries_removed": String(statistics.duplicateEntryCount),
            "first_party_character_dataset_name": "Jiukong first-party character readings",
            "first_party_character_entries": String(characterStatistics.entryCount),
            "first_party_unique_characters": String(characterStatistics.uniqueCharacterCount),
            "first_party_character_transformation": "Validated original TSV rows; reused each character's pinned CNS code and source position; rejected duplicate CNS readings.",
            "general_repertoire_dataset_name": "Jiukong first-party general-repertoire additions",
            "general_repertoire_additions": String(generalRepertoireAdditionCount),
            "general_repertoire_transformation": "Validated original TSV rows; each listed character must already be a dictionary character with a CNS code outside planes 1-2. Listed characters are offered without the rare-character setting for every reading; their CNS code, source position, and usage tier are unchanged.",
            "phrase_dataset_name": "Jiukong first-party phrase lexicon",
            "phrase_entries": String(phraseStatistics.entryCount),
            "phrase_pronunciation_sequences": String(
                phraseStatistics.pronunciationSequenceCount
            ),
            "phrase_transformation": "Validated original TSV rows; encoded exact pronunciation sequences; preserved repository source order; no imported frequency data.",
            "unique_phrases": String(phraseStatistics.uniquePhraseCount),
            "first_party_attested_character_readings": String(
                phraseAttestationStatistics.distinctCharacterReadingCount
            ),
            "first_party_character_reading_attestations": String(
                phraseAttestationStatistics.totalCharacterReadingCount
            ),
            "first_party_attestation_transformation": "Counted exact (character, reading) occurrences only in Jiukong's manually authored phrase TSV; excluded both government-sourced phrase datasets. Used only as a within-tier candidate-order signal, not represented as corpus frequency.",
            "default_character_ranking_entries": String(defaultRankingStatistics.characterEntryCount),
            "default_character_ranking_selections": String(defaultRankingStatistics.characterSelectionCount),
            "default_phrase_ranking_entries": String(defaultRankingStatistics.phraseEntryCount),
            "default_phrase_ranking_selections": String(defaultRankingStatistics.phraseSelectionCount),
            "default_ranking_dataset_name": "Jiukong first-party default selection ranking",
            "default_ranking_transformation": "Captured selection counts from Jiukong's own user-data snapshot; discarded timestamps, pins, sync state, and phrases absent from the reviewed built-in dictionaries. Used only as a timeless baseline ranking prior; introduces no dictionary entry.",
            "idiom_dataset_name": "MOE 《成語典》 government-sourced idiom lexicon (1,642 主條 four-character entries)",
            "idiom_entries": String(idiomStatistics.entryCount),
            "idiom_pronunciation_sequences": String(
                idiomStatistics.pronunciationSequenceCount
            ),
            "unique_idioms": String(idiomStatistics.uniquePhraseCount),
            "idiom_transformation": "Headword and reading fields only, copied verbatim from the Ministry's 《成語典》 2020 database; every other column discarded; tone-sandhi （變） variant readings dropped in favor of the primary reading; every syllable cross-checked against this dictionary's own CNS11643-backed character readings. CC BY-ND 3.0 TW, not first-party; see Data/MOEIdioms/README.md.",
            "revised_dictionary_dataset_name": "MOE 《重編國語辭典修訂本》 government-sourced four-character phrase lexicon",
            "revised_dictionary_entries": String(revisedDictionaryStatistics.entryCount),
            "revised_dictionary_pronunciation_sequences": String(
                revisedDictionaryStatistics.pronunciationSequenceCount
            ),
            "unique_revised_dictionary_phrases": String(revisedDictionaryStatistics.uniquePhraseCount),
            "revised_dictionary_transformation": "Headword and reading fields only, copied verbatim from the Ministry's 《重編國語辭典修訂本》 database; every other column discarded; four-character entries only; a poly-pronunciation entry keeps only its primary (多音排序 = 1) reading; every syllable cross-checked against this dictionary's own CNS11643-backed character readings, so erhua-fused and neutral-tone colloquial readings not already attested there are excluded rather than invented. CC BY-ND 3.0 TW, not first-party; see Data/MOERevisedDictionary/README.md.",
            "frequency_tier_dataset_name": "MOE 常用/次常用國字標準字體表 + Jiukong first-party heteronym overrides",
            "frequency_tier_common_characters": String(frequencyTierStatistics.commonCharacterCount),
            "frequency_tier_semi_common_characters": String(frequencyTierStatistics.semiCommonCharacterCount),
            "frequency_tier_heteronym_overrides": String(frequencyTierStatistics.heteronymOverrideCount),
            "frequency_tier_transformation": "Character tier 0/1 taken verbatim from the two MOE standard tables (public-domain government promulgations); tier 2 is the default for a character in neither table; a manually reviewed (character, reading) override, verified against this snapshot, wins over the character tier. No private corpus or other input method's frequency data."
        ]
        for (archiveName, hash) in manifest.archiveSHA256 {
            values["sha256_\(archiveName)"] = hash
        }
        for sourceFile in manifest.sourceFiles {
            values["sha256_source_\(sourceFile.name)"] = sourceFile.sha256
        }
        return values
    }

    private static func validateOutputURL(
        _ outputURL: URL,
        sourceDirectory: URL,
        characterSourceURL: URL?,
        generalRepertoireSourceURL: URL?,
        phraseSourceURL: URL?,
        idiomSourceURL: URL?,
        revisedDictionarySourceURL: URL?,
        defaultCharacterRankingURL: URL?,
        defaultPhraseRankingURL: URL?
    ) throws {
        let sourcePath = sourceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
            .path
        let outputPath = outputURL.deletingLastPathComponent()
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .appendingPathComponent(outputURL.lastPathComponent)
            .path
        if outputPath == sourcePath
            || outputPath.hasPrefix(sourcePath + "/") {
            throw DictionaryDatabaseBuilderError.unsafeOutput(
                path: outputURL.path,
                reason: "the output is the source directory or one of its descendants"
            )
        }

        if let characterSourceURL {
            let characterSourcePath = characterSourceURL.standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            if outputPath == characterSourcePath {
                throw DictionaryDatabaseBuilderError.unsafeOutput(
                    path: outputURL.path,
                    reason: "the output is the character source file"
                )
            }
        }


        if let phraseSourceURL {
            let phraseSourcePath = phraseSourceURL.standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            if outputPath == phraseSourcePath {
                throw DictionaryDatabaseBuilderError.unsafeOutput(
                    path: outputURL.path,
                    reason: "the output is the phrase source file"
                )
            }
        }

        if let idiomSourceURL {
            let idiomSourcePath = idiomSourceURL.standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            if outputPath == idiomSourcePath {
                throw DictionaryDatabaseBuilderError.unsafeOutput(
                    path: outputURL.path,
                    reason: "the output is the idiom source file"
                )
            }
        }

        if let revisedDictionarySourceURL {
            let revisedDictionarySourcePath = revisedDictionarySourceURL
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            if outputPath == revisedDictionarySourcePath {
                throw DictionaryDatabaseBuilderError.unsafeOutput(
                    path: outputURL.path,
                    reason: "the output is the revised dictionary source file"
                )
            }
        }

        for (name, sourceURL) in [
            ("general-repertoire source file", generalRepertoireSourceURL),
            ("default character-ranking source file", defaultCharacterRankingURL),
            ("default phrase-ranking source file", defaultPhraseRankingURL),
        ] {
            guard let sourceURL else { continue }
            let sourcePath = sourceURL.standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            if outputPath == sourcePath {
                throw DictionaryDatabaseBuilderError.unsafeOutput(
                    path: outputURL.path,
                    reason: "the output is the \(name)"
                )
            }
        }

        var fileStatus = stat()
        if Darwin.lstat(outputURL.path, &fileStatus) == 0 {
            guard fileStatus.st_mode & S_IFMT == S_IFREG else {
                throw DictionaryDatabaseBuilderError.unsafeOutput(
                    path: outputURL.path,
                    reason: "an existing output must be a regular file"
                )
            }
        } else if errno != ENOENT {
            throw DictionaryDatabaseBuilderError.unsafeOutput(
                path: outputURL.path,
                reason: String(cString: strerror(errno))
            )
        }
    }
}
