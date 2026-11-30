import Foundation

final class CharacterCandidateProvider {
    private static let customReadingBaseFrequency = 32.0

    private let dictionary: CharacterDictionary
    private let learning: (any UserLearningProviding)?
    private let customReadings: (any CustomReadingProviding)?
    private let ranker: CandidateRanker
    private let isAutomaticLearningEnabled: () -> Bool
    private let showsRareCandidates: () -> Bool
    private let isCandidateDisplayable: (String) -> Bool
    private let now: () -> Date

    init(
        dictionary: CharacterDictionary,
        learning: (any UserLearningProviding)? = nil,
        customReadings: (any CustomReadingProviding)? = CustomReadingService.shared,
        ranker: CandidateRanker = CandidateRanker(),
        isAutomaticLearningEnabled: @escaping () -> Bool = { true },
        showsRareCandidates: @escaping () -> Bool = { false },
        isCandidateDisplayable: @escaping (String) -> Bool = { _ in true },
        now: @escaping () -> Date = Date.init
    ) {
        self.dictionary = dictionary
        self.learning = learning
        self.customReadings = customReadings
        self.ranker = ranker
        self.isAutomaticLearningEnabled = isAutomaticLearningEnabled
        self.showsRareCandidates = showsRareCandidates
        self.isCandidateDisplayable = isCandidateDisplayable
        self.now = now
    }

    /// `uncommittedSelections` holds the character choices already made in
    /// the still-uncommitted composition, as reading → character → count.
    /// Those choices are learned when the composition commits, so the chooser
    /// counts and ranks them now: a character chosen earlier in the same
    /// sentence is offered as already used.
    func candidates(
        for pronunciation: String,
        phraseQueries: [CompositionPhraseQuery] = [],
        uncommittedSelections: [String: [String: Int64]] = [:]
    ) throws -> [Candidate] {
        let includesRareCandidates = showsRareCandidates()
        let lookupAt = now()
        let uncommittedSelections = isAutomaticLearningEnabled()
            ? uncommittedSelections
            : [:]
        let phraseCandidates = try exactPhraseCandidates(
            for: pronunciation,
            queries: phraseQueries
        )
        let contextPhraseLengths = savedPhraseContinuations(
            in: phraseCandidates,
            queries: phraseQueries
        )
        let exactDictionaryCandidates = try dictionaryCandidates(
            for: pronunciation,
            includesRareCandidates: includesRareCandidates,
            rankOffset: 0,
            contextPhraseLengths: contextPhraseLengths,
            uncommittedSelections: uncommittedSelections,
            at: lookupAt
        )
        let dictionaryTexts = Set(exactDictionaryCandidates.map(\.text))
        let customCandidates = customReadingCandidates(
            for: pronunciation,
            excluding: dictionaryTexts,
            contextPhraseLengths: contextPhraseLengths,
            uncommittedSelections: uncommittedSelections,
            at: lookupAt
        )
        var characterCandidates = customCandidates + exactDictionaryCandidates

        // Neutral tone remains a convenient "don't care which tone"
        // shortcut in fast/casual speech. First tone is different: Space is
        // an explicit tone key in every supported layout, so widening it
        // would let a learned candidate from another tone replace the typed
        // reading and break exact phrase lookup (for example, ㄐㄧㄣ ㄊㄧㄢ
        // must still be able to resolve to 「今天」). Custom aliases are also
        // exact: a reading the user added never implicitly creates aliases for
        // the other four tones.
        if let body = CanonicalBopomofoReading.neutralToneBody(
            of: pronunciation
        ) {
            var seenText = Set(characterCandidates.map(\.text))
            let otherTonedReadings = CanonicalBopomofoReading
                .tonedReadings(forBody: body)
                .filter { $0 != pronunciation }
            for tonedReading in otherTonedReadings {
                let tonedCandidates = try dictionaryCandidates(
                    for: tonedReading,
                    includesRareCandidates: includesRareCandidates,
                    rankOffset: characterCandidates.count,
                    uncommittedSelections: uncommittedSelections,
                    at: lookupAt
                ).filter { seenText.insert($0.text).inserted }
                characterCandidates.append(contentsOf: tonedCandidates)
            }
        }

        let displayableCandidates = (phraseCandidates + characterCandidates)
            .filter { isCandidateDisplayable($0.text) }
        var ordinaryCandidates = ranker.ranked(
            displayableCandidates.filter { $0.provisionalSplit == nil },
            at: lookupAt
        )
        let splitCandidates = ranker.ranked(
            displayableCandidates.filter { $0.provisionalSplit != nil },
            at: lookupAt
        )
        guard !ordinaryCandidates.isEmpty else {
            return []
        }

        // A phrase that splits a provisional phrase is only for the chooser.
        // It never becomes the first candidate, so continued typing keeps the
        // provisional phrase exactly as before. It follows the ordinary
        // multi-reading phrases and precedes the remaining characters, which
        // keeps it near the front of the chooser.
        let ordinaryPhraseEnd = ordinaryCandidates.lastIndex {
            $0.type == .phrase && $0.pronunciationSequence.count > 1
        }.map { $0 + 1 } ?? 0
        ordinaryCandidates.insert(
            contentsOf: splitCandidates,
            at: max(1, ordinaryPhraseEnd)
        )
        return ordinaryCandidates
    }

    private func customReadingCandidates(
        for pronunciation: String,
        excluding dictionaryTexts: Set<String>,
        contextPhraseLengths: [String: Int],
        uncommittedSelections: [String: [String: Int64]],
        at lookupAt: Date
    ) -> [Candidate] {
        let learningRecords = learningRecords(
            for: pronunciation,
            uncommittedSelections: uncommittedSelections,
            at: lookupAt
        )
        return (customReadings?.customReadings(for: pronunciation) ?? [])
            .filter { !dictionaryTexts.contains($0.character) }
            .enumerated()
            .map { index, record in
                let learningRecord = learningRecords[record.character]
                return Candidate(
                    text: record.character,
                    pronunciation: pronunciation,
                    baseRank: index,
                    sourceOrder: Int64(index),
                    baseFrequency: Self.customReadingBaseFrequency,
                    userFrequency: learningRecord?.selectionCount ?? 0,
                    lastUsed: learningRecord?.lastSelectedAt,
                    pinned: learningRecord?.pinned ?? false,
                    contextPhraseLength: contextPhraseLengths[
                        record.character
                    ] ?? 0
                )
            }
    }

    private func dictionaryCandidates(
        for pronunciation: String,
        includesRareCandidates: Bool,
        rankOffset: Int,
        contextPhraseLengths: [String: Int] = [:],
        uncommittedSelections: [String: [String: Int64]],
        at lookupAt: Date
    ) throws -> [Candidate] {
        let learningRecords = learningRecords(
            for: pronunciation,
            uncommittedSelections: uncommittedSelections,
            at: lookupAt
        )
        return try dictionary.candidateEntries(for: pronunciation)
            .filter {
                includesRareCandidates
                    || $0.isInGeneralCandidateRepertoire
            }
            .enumerated()
            .map { index, entry in
                let learningRecord = learningRecords[entry.text]
                let phraseCount = max(0, entry.firstPartyPhraseCount)
                // The phrase-attestation component orders entries within an
                // MOE tier: count / (count + 1) stays below one, so that
                // component alone cannot cross a tier boundary. The captured
                // first-party selection prior is deliberately stronger and
                // may promote a repeatedly chosen entry across tiers.
                let firstPartyPhraseBonus = Double(phraseCount)
                    / (Double(phraseCount) + 1)
                let defaultSelectionBonus = ranker.frequencyBonus(
                    selectionCount: entry.defaultSelectionCount
                )
                return Candidate(
                    text: entry.text,
                    pronunciation: pronunciation,
                    baseRank: rankOffset + index,
                    sourceOrder: entry.sourceOrder,
                    baseFrequency: Double(2 - entry.usageTier)
                        + firstPartyPhraseBonus
                        + defaultSelectionBonus,
                    userFrequency: learningRecord?.selectionCount ?? 0,
                    lastUsed: learningRecord?.lastSelectedAt,
                    pinned: learningRecord?.pinned ?? false,
                    contextPhraseLength: contextPhraseLengths[entry.text] ?? 0
                )
            }
    }

    /// Stored learning plus the choices the pending commit will add. An
    /// uncommitted choice is the most recent use, so it also wins an
    /// equal-count tie, exactly as it will after the commit.
    private func learningRecords(
        for pronunciation: String,
        uncommittedSelections: [String: [String: Int64]],
        at lookupAt: Date
    ) -> [String: CharacterLearningRecord] {
        // Without a learning store the commit records nothing either.
        guard let learning else {
            return [:]
        }
        var records = learning.records(for: pronunciation)
        for (character, count) in uncommittedSelections[pronunciation] ?? [:]
        where count > 0 {
            let stored = records[character]
            records[character] = CharacterLearningRecord(
                character: character,
                pronunciation: pronunciation,
                selectionCount: (stored?.selectionCount ?? 0) + count,
                lastSelectedAt: lookupAt,
                pinned: stored?.pinned ?? false
            )
        }
        return records
    }

    /// Final characters of saved phrases that continue the displayed text.
    ///
    /// A saved phrase starting inside a provisional phrase is a chooser-only
    /// split, because accepting it would rewrite the provisional phrase. When
    /// its leading characters already equal the displayed text, though, only
    /// its final character is new: 「試試」 after the provisional 「測試」 just
    /// adds 「試」. That character is offered first instead, leaving the
    /// provisional phrase and the new single reading exactly as ordinary
    /// typing would, so a following phrase such as 「是否」 can still form.
    ///
    /// Each character maps to the reading count of its longest such phrase.
    private func savedPhraseContinuations(
        in phraseCandidates: [Candidate],
        queries: [CompositionPhraseQuery]
    ) -> [String: Int] {
        var displayedTextByReadings: [[String]: String] = [:]
        for query in queries {
            if let displayedText = query.provisionalSuffixText,
               displayedTextByReadings[query.pronunciationSequence] == nil {
                displayedTextByReadings[query.pronunciationSequence] =
                    displayedText
            }
        }

        var result: [String: Int] = [:]
        for candidate in phraseCandidates {
            guard candidate.isUserPhrase,
                  candidate.provisionalSplit != nil,
                  candidate.outputPattern.markers.last
                    == PhraseOutputPattern.readingMarker,
                  let finalCharacter = candidate.text.last,
                  let displayedText = displayedTextByReadings[
                      candidate.pronunciationSequence
                  ],
                  String(candidate.text.dropLast()) == displayedText else {
                continue
            }
            let length = candidate.pronunciationSequence.count
            result[String(finalCharacter)] = max(
                result[String(finalCharacter)] ?? 0,
                length
            )
        }
        return result
    }

    @discardableResult
    func addUserPhrase(
        phrase: String,
        pronunciationSequence: [String],
        outputPattern: PhraseOutputPattern? = nil
    ) -> Bool {
        guard let identity = try? UserPhraseValidator.validate(
            phrase: phrase,
            pronunciationSequence: pronunciationSequence,
            outputPattern: outputPattern
        ) else {
            return false
        }
        return learning?.addPhrase(
            phrase: identity.phrase,
            pronunciationSequence: identity.pronunciationSequence,
            outputPattern: identity.outputPattern,
            createdAt: now()
        ) ?? false
    }

    /// Removes exactly one user-authored phrase identity, leaving any built-in
    /// phrase with the same identity alone. This is the undo for an explicit
    /// save, so it must not decide anything about the dictionary's own entry.
    /// Validation keeps the undo from broadening into a text-only delete that
    /// could remove a different reading of the same phrase.
    @discardableResult
    func deleteUserPhrase(
        phrase: String,
        pronunciationSequence: [String]
    ) -> Bool {
        guard let identity = try? UserPhraseValidator.validate(
            phrase: phrase,
            pronunciationSequence: pronunciationSequence
        ) else {
            return false
        }
        return learning?.deletePhrase(
            phrase: identity.phrase,
            pronunciationSequence: identity.pronunciationSequence
        ) ?? false
    }

    /// Removes one phrase candidate from the candidate window for good.
    ///
    /// A user-authored row is deleted outright. An identity the built-in
    /// dictionary also carries additionally records a suppression in the
    /// user's own database, so a dictionary shipped with a later app update
    /// cannot bring the phrase back and the user's own list keeps converging
    /// on what they type. A phrase the dictionary never had leaves no
    /// suppression, which keeps the restore list to genuine built-in entries.
    @discardableResult
    func deletePhraseCandidate(
        phrase: String,
        pronunciationSequence: [String],
        isUserPhrase: Bool
    ) -> Bool {
        guard let identity = try? UserPhraseValidator.validate(
            phrase: phrase,
            pronunciationSequence: pronunciationSequence
        ) else {
            return false
        }
        var removed = false
        if isUserPhrase {
            removed = learning?.deletePhrase(
                phrase: identity.phrase,
                pronunciationSequence: identity.pronunciationSequence
            ) ?? false
        }

        var suppressed = false
        if dictionaryContainsPhrase(identity) {
            suppressed = learning?.suppressPhrase(
                phrase: identity.phrase,
                pronunciationSequence: identity.pronunciationSequence,
                at: now()
            ) ?? false
        }
        return removed || suppressed
    }

    /// A dictionary read failure must not turn a delete into a silent no-op,
    /// so an unreadable dictionary is treated as not carrying the phrase and
    /// the user-authored removal above still stands.
    private func dictionaryContainsPhrase(
        _ identity: ValidatedUserPhrase
    ) -> Bool {
        (try? dictionary.containsPhrase(
            identity.phrase,
            pronunciationSequence: identity.pronunciationSequence
        )) ?? false
    }

    /// Lets a previously removed built-in phrase appear again.
    @discardableResult
    func restorePhrase(
        phrase: String,
        pronunciationSequence: [String]
    ) -> Bool {
        guard let identity = try? UserPhraseValidator.validate(
            phrase: phrase,
            pronunciationSequence: pronunciationSequence
        ) else {
            return false
        }
        return learning?.restorePhrase(
            phrase: identity.phrase,
            pronunciationSequence: identity.pronunciationSequence
        ) ?? false
    }

    /// Removes only the explicit pin represented by a candidate. Character
    /// selection counts and user-authored phrases remain intact.
    @discardableResult
    func removePin(from candidate: Candidate) -> Bool {
        guard candidate.pinned, let learning else {
            return false
        }

        switch candidate.type {
        case .character:
            guard candidate.text.count == 1,
                  candidate.pronunciationSequence.count == 1,
                  let pronunciation = candidate.pronunciationSequence.first,
                  !pronunciation.isEmpty else {
                return false
            }
            learning.setPinned(
                false,
                character: candidate.text,
                pronunciation: pronunciation
            )
        case .phrase:
            guard let identity = try? UserPhraseValidator.validate(
                phrase: candidate.text,
                pronunciationSequence: candidate.pronunciationSequence,
                outputPattern: candidate.outputPattern
            ) else {
                return false
            }
            learning.setPhrasePinned(
                false,
                phrase: identity.phrase,
                pronunciationSequence: identity.pronunciationSequence
            )
        }
        return true
    }

    /// Implicit learning only. Existing counts still rank candidates while the
    /// setting is off, and an explicit `addUserPhrase` remains available,
    /// because the user asked for that phrase directly.
    func recordCommittedSelection(
        _ candidate: Candidate,
        reason: CandidateCommitReason
    ) {
        guard reason.recordsCandidateSelection,
              isAutomaticLearningEnabled() else {
            return
        }

        switch candidate.type {
        case .character:
            guard !candidate.text.isEmpty,
                  candidate.pronunciationSequence.count == 1,
                  let pronunciation = candidate.pronunciationSequence.first,
                  !pronunciation.isEmpty else {
                return
            }
            learning?.recordSelection(
                character: candidate.text,
                pronunciation: pronunciation
            )
        case .phrase:
            guard let identity = try? UserPhraseValidator.validate(
                phrase: candidate.text,
                pronunciationSequence: candidate.pronunciationSequence,
                outputPattern: candidate.outputPattern
            ), identity.phrase == candidate.text,
                  identity.pronunciationSequence
                    == candidate.pronunciationSequence else {
                return
            }
            let selectedAt = now()
            _ = learning?.addPhrase(
                phrase: candidate.text,
                pronunciationSequence: candidate.pronunciationSequence,
                outputPattern: candidate.outputPattern,
                createdAt: selectedAt
            )
            learning?.recordPhraseSelection(
                phrase: candidate.text,
                pronunciationSequence: candidate.pronunciationSequence,
                at: selectedAt
            )
        }
    }

    private func exactPhraseCandidates(
        for pronunciation: String,
        queries: [CompositionPhraseQuery]
    ) throws -> [Candidate] {
        var seenQueries: Set<[String]> = []
        var seenCandidates: Set<CandidateID> = []
        var standaloneTexts: [String: String] = [:]
        var result: [Candidate] = []
        for query in queries {
            let readings = query.pronunciationSequence
            guard readings.last == pronunciation,
                  (1 ... UserPhraseValidator.allowedUnitCount.upperBound)
                    .contains(readings.count),
                  seenQueries.insert(readings).inserted else {
                continue
            }

            // A split leaves the provisional phrase's leading readings
            // behind as the character each reading would show on its own.
            var provisionalSplit: ProvisionalPhraseSplit?
            if let remainderReadings = query.provisionalRemainderReadings {
                var remainderTexts: [String] = []
                for reading in remainderReadings {
                    if standaloneTexts[reading] == nil {
                        standaloneTexts[reading] = try candidates(for: reading)
                            .first?.text
                    }
                    guard let text = standaloneTexts[reading] else {
                        break
                    }
                    remainderTexts.append(text)
                }
                guard remainderTexts.count == remainderReadings.count else {
                    continue
                }
                provisionalSplit = ProvisionalPhraseSplit(
                    remainderTexts: remainderTexts
                )
            }

            // A removed built-in phrase is filtered out of the dictionary's
            // own results only. A user-authored row with the same identity is
            // an explicit choice and still shows. Most reading sequences match
            // no phrase at all, so the suppression read only happens when the
            // dictionary actually returned something to filter.
            let matchedEntries = try dictionary.phraseEntries(for: readings)
            let suppressedTexts = matchedEntries.isEmpty
                ? []
                : learning?.suppressedPhrases(for: readings) ?? []
            let dictionaryEntries = matchedEntries
                .filter { !suppressedTexts.contains($0.text) }
            let dictionaryEntriesByText = Dictionary(
                uniqueKeysWithValues: dictionaryEntries.map { ($0.text, $0) }
            )

            for record in learning?.phraseRecords(for: readings) ?? [] {
                guard record.pronunciationSequence == readings,
                      let identity = try? UserPhraseValidator.validate(
                          phrase: record.phrase,
                          pronunciationSequence: readings,
                          outputPattern: record.outputPattern
                      ), identity.phrase == record.phrase,
                      identity.pronunciationSequence == readings,
                      phrasePatternIsCompatible(
                          identity.outputPattern,
                          text: identity.phrase,
                          query: query
                      ) else {
                    continue
                }
                let candidate = Candidate(
                    text: record.phrase,
                    pronunciationSequence: readings,
                    type: .phrase,
                    baseRank: result.count,
                    sourceOrder: record.phraseID,
                    baseFrequency: ranker.frequencyBonus(
                        selectionCount: dictionaryEntriesByText[
                            record.phrase
                        ]?.defaultSelectionCount ?? 0
                    ),
                    userFrequency: record.selectionCount,
                    lastUsed: record.lastUsedAt,
                    pinned: record.pinned,
                    isUserPhrase: true,
                    outputPattern: record.outputPattern,
                    provisionalSplit: provisionalSplit
                )
                guard seenCandidates.insert(candidate.id).inserted else {
                    continue
                }
                result.append(candidate)
            }

            for entry in dictionaryEntries {
                guard entry.pronunciationSequence == readings,
                      phrasePatternIsCompatible(
                          entry.outputPattern,
                          text: entry.text,
                          query: query
                      ) else {
                    continue
                }
                let candidate = Candidate(
                    text: entry.text,
                    pronunciationSequence: readings,
                    type: .phrase,
                    baseRank: result.count,
                    sourceOrder: entry.sourceOrder,
                    baseFrequency: ranker.frequencyBonus(
                        selectionCount: entry.defaultSelectionCount
                    ),
                    outputPattern: entry.outputPattern,
                    provisionalSplit: provisionalSplit
                )
                guard seenCandidates.insert(candidate.id).inserted else {
                    continue
                }
                result.append(candidate)
            }
        }
        return result
    }

    private func phrasePatternIsCompatible(
        _ pattern: PhraseOutputPattern,
        text: String,
        query: CompositionPhraseQuery
    ) -> Bool {
        guard pattern.validates(
            text: text,
            readingCount: query.pronunciationSequence.count
        ) else {
            return false
        }
        guard query.existingOutputPattern?.containsPunctuation == true else {
            return true
        }
        let markers = pattern.markers
        guard let finalReadingIndex = markers.lastIndex(
            of: PhraseOutputPattern.readingMarker
        ) else {
            return false
        }
        let prefixMarkers = String(markers[..<finalReadingIndex])
        guard prefixMarkers == query.existingOutputPattern?.rawValue else {
            return false
        }
        let prefixCharacters = Array(text)[..<finalReadingIndex]
        let punctuation = zip(prefixCharacters, markers[..<finalReadingIndex])
            .compactMap { character, marker in
                marker == PhraseOutputPattern.punctuationMarker
                    ? String(character)
                    : nil
            }.joined()
        return punctuation == query.existingPunctuationText
    }
}

private extension CandidateCommitReason {
    var recordsCandidateSelection: Bool {
        switch self {
        case .space,
             .returnKey,
             .number,
             .mouse,
             .automaticContinuation,
             .implicitPassThrough,
             .lifecycle,
             .clientHandoff,
             .punctuation:
            return true
        }
    }
}
