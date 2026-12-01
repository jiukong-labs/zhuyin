import Foundation
import XCTest

final class CharacterCandidateProviderTests: XCTestCase {
    func testContinuousCalendarTypingExtendsPreviewAndLearnsOnlyFinalPhrase() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(dictionary: try makeDictionary(), learning: learning)
        var buffer = CompositionBuffer()
        let readings = ["ㄒㄧㄥˊ", "ㄕˋ", "ㄌㄧˋ"]

        for (index, reading) in readings.enumerated() {
            let candidates = try provider.candidates(
                for: reading,
                phraseQueries: buffer.phraseLookupQueries(appending: reading)
            )
            let session = try XCTUnwrap(CandidateSession(
                pronunciation: reading, candidates: candidates
            ))
            let preview = try XCTUnwrap(CompositionPresentation.make(
                buffer: buffer, previewing: session.preferredCandidate
            ))
            if index == 1 { XCTAssertEqual(preview.text, "形式") }
            if index == 2 { XCTAssertEqual(preview.text, "行事曆") }
            XCTAssertTrue(buffer.acceptCandidate(
                session.preferredCandidate,
                reason: session.commitReason(for: .implicitPassThrough)
            ))
        }

        XCTAssertEqual(buffer.text, "行事曆")
        XCTAssertEqual(buffer.pronunciationSequence, readings)
        XCTAssertTrue(learning.recordedSelections.isEmpty)
        XCTAssertTrue(learning.recordedPhraseSelections.isEmpty)
        let snapshot = try XCTUnwrap(buffer.takeCommitSnapshot())
        XCTAssertEqual(snapshot.pendingCandidateSelections.map { $0.candidate.text }, ["行事曆"])
        for selection in snapshot.pendingCandidateSelections {
            provider.recordCommittedSelection(selection.candidate, reason: selection.reason)
        }
        XCTAssertEqual(learning.recordedPhraseSelections.map(\.phrase), ["行事曆"])
        XCTAssertTrue(learning.recordedSelections.isEmpty)
    }

    func testProviderWithoutPersonalLearningUsesBuiltInDefaultRanking() throws {
        let dictionary = try makeDictionary()
        let provider = CharacterCandidateProvider(dictionary: dictionary)

        let candidates = try provider.candidates(for: "ㄨㄛˇ")

        // No personal learning history is needed for the captured first-party
        // default selection prior. Remaining ties use the MOE usage tier,
        // Jiukong phrase attestations, and finally CNS source order.
        let expectedOrder = try dictionary.candidateEntries(for: "ㄨㄛˇ")
            .filter(\.isInGeneralCandidateRepertoire)
            .sorted { lhs, rhs in
                if lhs.usageTier != rhs.usageTier {
                    return lhs.usageTier < rhs.usageTier
                }
                if lhs.firstPartyPhraseCount != rhs.firstPartyPhraseCount {
                    return lhs.firstPartyPhraseCount
                        > rhs.firstPartyPhraseCount
                }
                return lhs.sourceOrder < rhs.sourceOrder
            }
            .map(\.text)
        XCTAssertEqual(candidates.map(\.text), expectedOrder)
        XCTAssertEqual(candidates.first?.text, "我")
        XCTAssertTrue(candidates.allSatisfy { candidate in
            candidate.type == .character
                && candidate.baseFrequency != nil
                && candidate.userFrequency == 0
                && candidate.lastUsed == nil
                && !candidate.pinned
        })
    }

    func testTiFourthToneOffersTiAsASelectableCandidate() throws {
        let provider = CharacterCandidateProvider(dictionary: try makeDictionary())

        XCTAssertTrue(try provider.candidates(for: "ㄊㄧˋ").contains { candidate in
            candidate.text == "剔" && candidate.pronunciation == "ㄊㄧˋ"
        })
    }

    func testOneCommittedSelectionMovesCharacterToFirst() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let learning = LearningSpy()
        learning.recordsByPronunciation["ㄐㄧㄢˋ"] = [
            "鍵": CharacterLearningRecord(
                character: "鍵",
                pronunciation: "ㄐㄧㄢˋ",
                selectionCount: 1,
                lastSelectedAt: now,
                pinned: false
            ),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            now: { now }
        )

        let candidates = try provider.candidates(for: "ㄐㄧㄢˋ")

        XCTAssertEqual(candidates.first?.text, "鍵")
        XCTAssertEqual(candidates.first?.baseRank, 22)
        XCTAssertEqual(candidates.first?.sourceOrder, 6_101)
        XCTAssertEqual(candidates.first?.userFrequency, 1)
        XCTAssertEqual(candidates.first?.lastUsed, now)
    }

    func testUncommittedChoiceCountsAsUsedBeforeTheCommit() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            now: { now }
        )

        // 「漸」 is not the built-in first choice for this reading.
        XCTAssertNotEqual(
            try provider.candidates(for: "ㄐㄧㄢˋ").first?.text,
            "漸"
        )
        let candidates = try provider.candidates(
            for: "ㄐㄧㄢˋ",
            uncommittedSelections: ["ㄐㄧㄢˋ": ["漸": 1]]
        )

        XCTAssertEqual(candidates.first?.text, "漸")
        XCTAssertEqual(candidates.first?.userFrequency, 1)
        XCTAssertEqual(candidates.first?.lastUsed, now)
        XCTAssertTrue(learning.recordedSelections.isEmpty)
    }

    func testUncommittedChoiceAddsToStoredCountAndWinsEqualCount() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let earlier = now.addingTimeInterval(-60)
        let learning = LearningSpy()
        learning.recordsByPronunciation["ㄐㄧㄢˋ"] = [
            "件": CharacterLearningRecord(
                character: "件",
                pronunciation: "ㄐㄧㄢˋ",
                selectionCount: 3,
                lastSelectedAt: earlier,
                pinned: false
            ),
            "鍵": CharacterLearningRecord(
                character: "鍵",
                pronunciation: "ㄐㄧㄢˋ",
                selectionCount: 2,
                lastSelectedAt: earlier,
                pinned: false
            ),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            now: { now }
        )

        XCTAssertEqual(
            try provider.candidates(for: "ㄐㄧㄢˋ").first?.text,
            "件"
        )
        let candidates = try provider.candidates(
            for: "ㄐㄧㄢˋ",
            uncommittedSelections: ["ㄐㄧㄢˋ": ["鍵": 1]]
        )
        XCTAssertEqual(candidates.prefix(2).map(\.text), ["鍵", "件"])
        XCTAssertEqual(candidates.first?.userFrequency, 3)
    }

    func testUncommittedChoiceIsIgnoredWhenAutomaticLearningIsOff() throws {
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: LearningSpy(),
            isAutomaticLearningEnabled: { false }
        )

        let candidates = try provider.candidates(
            for: "ㄐㄧㄢˋ",
            uncommittedSelections: ["ㄐㄧㄢˋ": ["漸": 1]]
        )

        XCTAssertNotEqual(candidates.first?.text, "漸")
        XCTAssertEqual(
            candidates.first { $0.text == "漸" }?.userFrequency,
            0
        )
    }

    func testPinnedLearningRecordOutranksOtherCandidates() throws {
        let learning = LearningSpy()
        learning.recordsByPronunciation["ㄨㄛˇ"] = [
            "婑": CharacterLearningRecord(
                character: "婑",
                pronunciation: "ㄨㄛˇ",
                selectionCount: 0,
                lastSelectedAt: nil,
                pinned: true
            ),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )

        XCTAssertEqual(
            try provider.candidates(for: "ㄨㄛˇ").first?.text,
            "婑"
        )
    }

    func testRemovePinFromCharacterKeepsItsLearningRecord() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        let candidate = Candidate(
            text: "鍵",
            pronunciation: "ㄐㄧㄢˋ",
            userFrequency: 12,
            pinned: true
        )

        XCTAssertTrue(provider.removePin(from: candidate))
        XCTAssertEqual(
            learning.characterPins,
            [
                CharacterPin(
                    character: "鍵",
                    pronunciation: "ㄐㄧㄢˋ",
                    pinned: false
                ),
            ]
        )
        XCTAssertTrue(learning.recordedSelections.isEmpty)
    }

    func testRemovePinRejectsCandidateThatIsNotPinned() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )

        XCTAssertFalse(
            provider.removePin(
                from: Candidate(text: "鍵", pronunciation: "ㄐㄧㄢˋ")
            )
        )
        XCTAssertTrue(learning.characterPins.isEmpty)
    }

    func testLearningRecordsForUnknownCharactersAreIgnored() throws {
        let learning = LearningSpy()
        learning.recordsByPronunciation["ㄨㄛˇ"] = [
            "不存在": CharacterLearningRecord(
                character: "不存在",
                pronunciation: "ㄨㄛˇ",
                selectionCount: 1_000,
                lastSelectedAt: Date(),
                pinned: true
            ),
        ]
        let dictionary = try makeDictionary()
        let provider = CharacterCandidateProvider(
            dictionary: dictionary,
            learning: learning
        )

        XCTAssertEqual(
            try provider.candidates(for: "ㄨㄛˇ").map(\.text),
            try dictionary.candidateEntries(for: "ㄨㄛˇ")
                .filter(\.isInGeneralCandidateRepertoire)
                .map(\.text)
        )
    }

    func testUnknownPronunciationReturnsNoCandidates() throws {
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary()
        )

        XCTAssertEqual(try provider.candidates(for: "not-zhuyin"), [])
    }

    func testNeutralToneQueryWidensAcrossOtherTonesOfTheSameBody() throws {
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary()
        )

        let candidates = try provider.candidates(for: "˙ㄅㄛ")

        // 蔔 is genuinely neutral tone (˙ㄅㄛ, as in 蘿蔔); 播 is canonically
        // fourth tone (ㄅㄛˋ) but neutral tone is a common "don't care which
        // tone" shortcut, so it must still be reachable here — tagged with
        // its own real reading, not the neutral query.
        XCTAssertTrue(candidates.contains { $0.text == "蔔" && $0.pronunciation == "˙ㄅㄛ" })
        XCTAssertTrue(candidates.contains { $0.text == "播" && $0.pronunciation == "ㄅㄛˋ" })
        XCTAssertTrue(candidates.allSatisfy { $0.type == .character })
        XCTAssertEqual(candidates.map(\.text).count, Set(candidates.map(\.text)).count)
    }

    func testFirstToneQueryDoesNotWidenAcrossOtherTonesOfTheSameBody() throws {
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary()
        )

        let candidates = try provider.candidates(for: "ㄅㄛ")

        // Space explicitly selects first tone. A fourth-tone candidate must
        // not replace that reading and poison a following exact phrase query.
        XCTAssertTrue(candidates.contains { $0.text == "波" && $0.pronunciation == "ㄅㄛ" })
        XCTAssertFalse(candidates.contains { $0.text == "播" })
        XCTAssertTrue(candidates.allSatisfy { $0.type == .character })
        XCTAssertTrue(candidates.allSatisfy { $0.pronunciation == "ㄅㄛ" })
    }

    func testFirstToneJinIgnoresLearnedFourthToneAndKeepsTodayReachable() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let learning = LearningSpy()
        learning.recordsByPronunciation["ㄐㄧㄣˋ"] = [
            "進": CharacterLearningRecord(
                character: "進",
                pronunciation: "ㄐㄧㄣˋ",
                selectionCount: 12,
                lastSelectedAt: now,
                pinned: false
            ),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            now: { now }
        )

        let firstToneCandidates = try provider.candidates(for: "ㄐㄧㄣ")

        XCTAssertTrue(firstToneCandidates.contains { $0.text == "今" })
        XCTAssertFalse(firstToneCandidates.contains { $0.text == "進" })
        XCTAssertTrue(
            firstToneCandidates.allSatisfy { $0.pronunciation == "ㄐㄧㄣ" }
        )

        var buffer = CompositionBuffer()
        XCTAssertTrue(
            buffer.acceptCandidate(
                Candidate(text: "金", pronunciation: "ㄐㄧㄣ"),
                reason: .implicitPassThrough
            )
        )
        let secondSyllableCandidates = try provider.candidates(
            for: "ㄊㄧㄢ",
            phraseQueries: buffer.phraseLookupQueries(appending: "ㄊㄧㄢ")
        )

        let today = try XCTUnwrap(secondSyllableCandidates.first)
        XCTAssertEqual(today.text, "今天")
        XCTAssertEqual(today.pronunciationSequence, ["ㄐㄧㄣ", "ㄊㄧㄢ"])
    }

    func testExplicitlyTonedQueryIsNotWidened() throws {
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary()
        )

        let candidates = try provider.candidates(for: "ㄅㄛˊ")

        XCTAssertFalse(candidates.contains { $0.text == "波" })
        XCTAssertFalse(candidates.contains { $0.text == "播" })
        XCTAssertTrue(candidates.allSatisfy { $0.pronunciation == "ㄅㄛˊ" })
    }

    func testProviderOmitsCandidatesRejectedByDisplayPolicy() throws {
        let dictionary = try makeDictionary()
        let unfilteredProvider = CharacterCandidateProvider(
            dictionary: dictionary,
            showsRareCandidates: { true }
        )
        let rejectedCharacter = "𢳀"
        let provider = CharacterCandidateProvider(
            dictionary: dictionary,
            showsRareCandidates: { true },
            isCandidateDisplayable: { $0 != rejectedCharacter }
        )

        let unfiltered = try unfilteredProvider.candidates(for: "ㄇㄚ")
        let filtered = try provider.candidates(for: "ㄇㄚ")

        XCTAssertTrue(unfiltered.contains { $0.text == rejectedCharacter })
        XCTAssertFalse(filtered.contains { $0.text == rejectedCharacter })
        XCTAssertEqual(
            filtered.map(\.text),
            unfiltered.map(\.text).filter { $0 != rejectedCharacter }
        )
    }

    func testGeneralCandidateScopeKeepsEverydayCandidatesAndOmitsRareOnes() throws {
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary()
        )
        let rareProvider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            showsRareCandidates: { true }
        )

        let texts = try provider.candidates(for: "ㄇㄚ").map(\.text)
        let everydayCharacters = ["媽", "嗎", "摩", "螞", "嬤"]
        for character in everydayCharacters {
            XCTAssertTrue(texts.contains(character))
        }
        XCTAssertFalse(texts.contains("嬷"))

        XCTAssertTrue(
            try rareProvider.candidates(for: "ㄇㄚ").contains {
                $0.text == "嬷"
            }
        )
    }

    func testReviewedLaterPlaneCharactersNeedNoRareSetting() throws {
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary()
        )

        XCTAssertTrue(
            try provider.candidates(for: "ㄆㄤˊ").contains { $0.text == "鰟" }
        )
        XCTAssertTrue(
            try provider.candidates(for: "ㄆㄧ").contains { $0.text == "鮍" }
        )

        var buffer = CompositionBuffer()
        let readings = ["ㄆㄤˊ", "ㄆㄧ"]
        var preview = ""
        for reading in readings {
            let candidates = try provider.candidates(
                for: reading,
                phraseQueries: buffer.phraseLookupQueries(appending: reading)
            )
            let session = try XCTUnwrap(CandidateSession(
                pronunciation: reading, candidates: candidates
            ))
            preview = try XCTUnwrap(CompositionPresentation.make(
                buffer: buffer, previewing: session.preferredCandidate
            )).text
            XCTAssertTrue(buffer.acceptCandidate(
                session.preferredCandidate,
                reason: session.commitReason(for: .implicitPassThrough)
            ))
        }

        XCTAssertEqual(preview, "鰟鮍")
        XCTAssertEqual(buffer.text, "鰟鮍")
    }

    func testNarrowYiHeteronymsFollowEverydayYiCandidates() throws {
        let provider = CharacterCandidateProvider(dictionary: try makeDictionary())
        let texts = try provider.candidates(for: "ㄧˋ").map(\.text)

        for everydayCharacter in ["易", "益", "異", "意", "義", "譯"] {
            let everydayIndex = try XCTUnwrap(texts.firstIndex(of: everydayCharacter))
            let foodIndex = try XCTUnwrap(texts.firstIndex(of: "食"))
            let shootIndex = try XCTUnwrap(texts.firstIndex(of: "射"))
            XCTAssertLessThan(everydayIndex, foodIndex)
            XCTAssertLessThan(everydayIndex, shootIndex)
        }
    }

    func testYiDefaultsUseCapturedSelectionRankingBeforePhraseEvidence() throws {
        let provider = CharacterCandidateProvider(dictionary: try makeDictionary())
        let texts = try provider.candidates(for: "ㄧˋ").map(\.text)

        XCTAssertEqual(
            Array(texts.prefix(16)),
            [
                "意", "譯", "議", "益", "施",
                // Captured selections keep the first five positions; the
                // expanded first-party lexicon orders the remaining ties.
                "義", "易", "異", "憶", "藝", "腋", "疫", "翌", "逸", "溢", "億",
            ]
        )
    }

    func testEveryCommitReasonRecordsCharacterSelection() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        let candidate = Candidate(
            text: "鍵",
            pronunciation: "ㄐㄧㄢˋ"
        )

        let reasons: [CandidateCommitReason] = [
            .space,
            .returnKey,
            .number(9),
            .mouse,
            .automaticContinuation,
            .implicitPassThrough,
            .lifecycle,
            .clientHandoff,
        ]
        for reason in reasons {
            provider.recordCommittedSelection(candidate, reason: reason)
        }

        XCTAssertEqual(
            learning.recordedSelections,
            Array(
                repeating: Selection(
                    character: "鍵",
                    pronunciation: "ㄐㄧㄢˋ"
                ),
                count: reasons.count
            )
        )
    }

    func testProviderMergesLongestFirstExactPhraseQueriesAheadOfCharacters() throws {
        let learning = LearningSpy()
        let longReadings = ["ㄐㄧㄡˇ", "ㄎㄨㄥ", "ㄕㄨ", "ㄖㄨˋ"]
        let shortReadings = ["ㄕㄨ", "ㄖㄨˋ"]
        learning.phraseRecordsByPronunciation[longReadings] = [
            makePhraseRecord(
                id: 10,
                phrase: "久空輸入",
                readings: longReadings
            ),
        ]
        learning.phraseRecordsByPronunciation[shortReadings] = [
            makePhraseRecord(
                id: 20,
                phrase: "輸入",
                readings: shortReadings
            ),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )

        let candidates = try provider.candidates(
            for: "ㄖㄨˋ",
            phraseQueries: [
                makePhraseQuery(longReadings),
                makePhraseQuery(shortReadings),
            ]
        )

        XCTAssertEqual(Array(candidates.prefix(2).map(\.text)), ["久空輸入", "輸入"])
        XCTAssertEqual(Array(candidates.prefix(2).map(\.type)), [.phrase, .phrase])
        XCTAssertTrue(candidates.prefix(2).allSatisfy(\.isUserPhrase))
        XCTAssertEqual(candidates.first?.baseFrequency, 0)
        XCTAssertGreaterThan(candidates[1].baseFrequency ?? 0, 0)
        XCTAssertEqual(
            learning.requestedPhraseReadings,
            [longReadings, shortReadings]
        )
        XCTAssertTrue(candidates.dropFirst(2).contains {
            $0.type == .character && !$0.isUserPhrase
        })
    }

    func testRevisionQueryIncludesSavedPhraseEndingAtFocusedUnit() throws {
        let learning = LearningSpy()
        let readings = ["ㄕㄜˋ", "ㄐㄧˋ"]
        learning.phraseRecordsByPronunciation[readings] = [
            makePhraseRecord(
                id: 30,
                phrase: "設計",
                readings: readings,
                selectionCount: 1
            ),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        var buffer = CompositionBuffer()
        XCTAssertNotNil(buffer.append(text: "設", pronunciation: "ㄕㄜˋ"))
        let focused = try XCTUnwrap(
            buffer.append(text: "計", pronunciation: "ㄐㄧˋ")
        )
        XCTAssertNotNil(buffer.append(text: "得", pronunciation: "ㄉㄜˊ"))

        let candidates = try provider.candidates(
            for: focused.pronunciation,
            phraseQueries: buffer.phraseLookupQueries(
                appending: focused.pronunciation,
                before: focused.id
            )
        )

        XCTAssertTrue(candidates.contains { candidate in
            candidate.text == "設計"
                && candidate.type == .phrase
                && candidate.isUserPhrase
                && candidate.userFrequency == 1
                && candidate.pronunciationSequence == readings
        })
        XCTAssertEqual(learning.requestedPhraseReadings, [readings])
    }

    /// 是維萱: continued typing turns ㄕˋ ㄨㄟˊ into the provisional 「視為」.
    /// The saved 「維萱」 must still be offered, yet even pinned it never
    /// becomes the preferred candidate that continued typing would accept.
    func testChooserOffersSavedPhraseAcrossProvisionalPhraseWithoutPreferringIt() throws {
        let learning = LearningSpy()
        let nameReadings = ["ㄨㄟˊ", "ㄒㄩㄢ"]
        learning.phraseRecordsByPronunciation[nameReadings] = [
            makePhraseRecord(
                id: 40,
                phrase: "維萱",
                readings: nameReadings,
                selectionCount: 4,
                pinned: true
            ),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        var buffer = CompositionBuffer()
        for reading in ["ㄕˋ", "ㄨㄟˊ"] {
            let session = try XCTUnwrap(CandidateSession(
                pronunciation: reading,
                candidates: try provider.candidates(
                    for: reading,
                    phraseQueries: buffer.phraseLookupQueries(
                        appending: reading,
                        minimumUnitCount: 1
                    )
                )
            ))
            XCTAssertTrue(buffer.acceptCandidate(
                session.preferredCandidate,
                reason: session.commitReason(for: .implicitPassThrough)
            ))
        }
        XCTAssertEqual(buffer.text, "視為")
        let standalone = try XCTUnwrap(provider.candidates(for: "ㄕˋ").first?.text)

        let candidates = try provider.candidates(
            for: "ㄒㄩㄢ",
            phraseQueries: buffer.phraseLookupQueries(
                appending: "ㄒㄩㄢ",
                minimumUnitCount: 1
            )
        )

        XCTAssertNil(candidates.first?.provisionalSplit)
        XCTAssertEqual(candidates.firstIndex { $0.text == "維萱" }, 1)
        let name = candidates[1]
        XCTAssertTrue(name.isUserPhrase)
        XCTAssertEqual(
            name.provisionalSplit,
            ProvisionalPhraseSplit(remainderTexts: [standalone])
        )
        XCTAssertTrue(buffer.acceptCandidate(name, reason: .number(2)))
        XCTAssertEqual(buffer.text, standalone + "維萱")

        let snapshot = try XCTUnwrap(buffer.takeCommitSnapshot())
        for selection in snapshot.pendingCandidateSelections {
            provider.recordCommittedSelection(
                selection.candidate,
                reason: selection.reason
            )
        }
        XCTAssertEqual(learning.recordedPhraseSelections.map(\.phrase), ["維萱"])
        XCTAssertEqual(
            learning.recordedSelections,
            [Selection(character: standalone, pronunciation: "ㄕˋ")]
        )
    }

    /// 測試試看: after the provisional 「測試」, the saved 「試試」 already agrees
    /// with the displayed 「試」, so its final 「試」 must beat the far more
    /// often chosen standalone 「是」 without rewriting 「測試」.
    func testSavedPhraseContinuingDisplayedTextLeadsCharacters() throws {
        let learning = makeTestingLearning(savesTryTry: true)
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )

        var buffer = try typeAutomatically(
            ["ㄘㄜˋ", "ㄕˋ"],
            provider: provider
        )
        XCTAssertEqual(buffer.text, "測試")
        let testingIDs = buffer.units.map(\.id)

        let candidates = try provider.candidates(
            for: "ㄕˋ",
            phraseQueries: buffer.phraseLookupQueries(
                appending: "ㄕˋ",
                minimumUnitCount: 1
            )
        )
        let preferred = try XCTUnwrap(candidates.first)
        XCTAssertEqual(preferred.text, "試")
        XCTAssertEqual(preferred.type, .character)
        XCTAssertEqual(preferred.contextPhraseLength, 2)
        XCTAssertEqual(
            candidates.first { $0.type == .character && $0.text == "是" }?
                .contextPhraseLength,
            0
        )

        buffer = try typeAutomatically(
            ["ㄕˋ", "ㄎㄢˋ"],
            provider: provider,
            startingWith: buffer
        )
        XCTAssertEqual(buffer.text, "測試試看")
        XCTAssertEqual(Array(buffer.units.prefix(2).map(\.id)), testingIDs)
    }

    func testUnsavedContinuationKeepsMostChosenCharacter() throws {
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: makeTestingLearning(savesTryTry: false)
        )

        let buffer = try typeAutomatically(
            ["ㄘㄜˋ", "ㄕˋ", "ㄕˋ", "ㄎㄢˋ"],
            provider: provider
        )

        XCTAssertEqual(buffer.text, "測試是看")
    }

    /// The continued character stays a single reading, so a following
    /// phrase can still claim it exactly as ordinary typing would.
    func testSavedPhraseContinuationStillJoinsFollowingPhrase() throws {
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: makeTestingLearning(savesTryTry: true)
        )

        let buffer = try typeAutomatically(
            ["ㄘㄜˋ", "ㄕˋ", "ㄕˋ", "ㄈㄡˇ"],
            provider: provider
        )

        XCTAssertEqual(buffer.text, "測試是否")
    }

    /// A saved phrase that disagrees with the displayed text would rewrite
    /// the provisional phrase, so it gives no character any context rank.
    func testSavedPhraseDisagreeingWithDisplayedTextGivesNoContext() throws {
        let learning = LearningSpy()
        learning.phraseRecordsByPronunciation[["ㄨㄟˊ", "ㄒㄩㄢ"]] = [
            makePhraseRecord(
                id: 40,
                phrase: "維萱",
                readings: ["ㄨㄟˊ", "ㄒㄩㄢ"],
                selectionCount: 4
            ),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        let buffer = try typeAutomatically(
            ["ㄕˋ", "ㄨㄟˊ"],
            provider: provider
        )
        XCTAssertEqual(buffer.text, "視為")

        let candidates = try provider.candidates(
            for: "ㄒㄩㄢ",
            phraseQueries: buffer.phraseLookupQueries(
                appending: "ㄒㄩㄢ",
                minimumUnitCount: 1
            )
        )

        XCTAssertTrue(candidates.allSatisfy { $0.contextPhraseLength == 0 })
        XCTAssertNotNil(candidates.first { $0.text == "維萱" }?.provisionalSplit)
    }

    func testChooserOffersBuiltInPhraseAcrossProvisionalPhraseAfterOrdinaryPhrases() throws {
        let provider = CharacterCandidateProvider(dictionary: try makeDictionary())
        var buffer = CompositionBuffer()
        buffer.append(text: "室", pronunciation: "ㄕˋ")
        XCTAssertTrue(buffer.acceptCandidate(
            Candidate(text: "室友", pronunciationSequence: ["ㄕˋ", "ㄧㄡˇ"], type: .phrase),
            reason: .automaticContinuation
        ))
        XCTAssertTrue(buffer.acceptCandidate(
            Candidate(text: "沒", pronunciation: "ㄇㄟˊ"),
            reason: .automaticContinuation
        ))
        let standalone = try XCTUnwrap(provider.candidates(for: "ㄕˋ").first?.text)

        let candidates = try provider.candidates(
            for: "ㄧㄡˇ",
            phraseQueries: buffer.phraseLookupQueries(
                appending: "ㄧㄡˇ",
                minimumUnitCount: 1
            )
        )

        XCTAssertEqual(candidates.first?.text, "沒有")
        XCTAssertNil(candidates.first?.provisionalSplit)
        let splitIndex = try XCTUnwrap(
            candidates.firstIndex { $0.provisionalSplit != nil }
        )
        XCTAssertEqual(splitIndex, 1)
        XCTAssertEqual(candidates[splitIndex].text, "有沒有")
        XCTAssertFalse(candidates[splitIndex].isUserPhrase)
        XCTAssertEqual(
            candidates[splitIndex].provisionalSplit,
            ProvisionalPhraseSplit(remainderTexts: [standalone])
        )
        XCTAssertEqual(candidates.filter { $0.provisionalSplit != nil }.count, 1)
        XCTAssertTrue(buffer.acceptCandidate(candidates[splitIndex], reason: .number(2)))
        XCTAssertEqual(buffer.text, standalone + "有沒有")
    }

    func testFirstPartyPhraseReplacesWrongAutomaticCharacterForTest() throws {
        let provider = CharacterCandidateProvider(dictionary: try makeDictionary())
        var buffer = CompositionBuffer()
        XCTAssertTrue(
            buffer.acceptCandidate(
                Candidate(text: "冊", pronunciation: "ㄘㄜˋ"),
                reason: .implicitPassThrough
            )
        )

        let candidates = try provider.candidates(
            for: "ㄕˋ",
            phraseQueries: buffer.phraseLookupQueries(appending: "ㄕˋ")
        )

        let preferred = try XCTUnwrap(candidates.first)
        XCTAssertEqual(preferred.text, "測試")
        XCTAssertEqual(preferred.type, .phrase)
        XCTAssertEqual(preferred.pronunciationSequence, ["ㄘㄜˋ", "ㄕˋ"])
        XCTAssertTrue(
            buffer.acceptCandidate(preferred, reason: .returnKey)
        )
        XCTAssertEqual(buffer.text, "測試")
    }

    func testFirstPartySentenceReplacesEveryProvisionalCharacter() throws {
        let provider = CharacterCandidateProvider(dictionary: try makeDictionary())
        var buffer = CompositionBuffer()
        for (text, reading) in [
            ("冊", "ㄘㄜˋ"),
            ("士", "ㄕˋ"),
            ("中", "ㄓㄨㄥ"),
            ("頃", "ㄑㄧㄥˇ"),
            ("梢", "ㄕㄠ"),
        ] {
            XCTAssertTrue(
                buffer.acceptCandidate(
                    Candidate(text: text, pronunciation: reading),
                    reason: .implicitPassThrough
                )
            )
        }

        let candidates = try provider.candidates(
            for: "ㄏㄡˋ",
            phraseQueries: buffer.phraseLookupQueries(appending: "ㄏㄡˋ")
        )

        let preferred = try XCTUnwrap(candidates.first)
        XCTAssertEqual(preferred.text, "測試中請稍後")
        XCTAssertEqual(preferred.type, .phrase)
        XCTAssertTrue(buffer.acceptCandidate(preferred, reason: .returnKey))
        XCTAssertEqual(buffer.text, "測試中請稍後")
    }

    func testFirstPartyPhrasesRemainLongestSuffixFirst() throws {
        let provider = CharacterCandidateProvider(dictionary: try makeDictionary())
        let longReadings = ["ㄈㄢˊ", "ㄊㄧˇ", "ㄓㄨㄥ", "ㄨㄣˊ"]
        let shortReadings = ["ㄓㄨㄥ", "ㄨㄣˊ"]

        let candidates = try provider.candidates(
            for: "ㄨㄣˊ",
            phraseQueries: [
                makePhraseQuery(longReadings),
                makePhraseQuery(shortReadings),
            ]
        )

        XCTAssertEqual(
            Array(candidates.filter { $0.type == .phrase }.prefix(2).map(\.text)),
            ["繁體中文", "中文"]
        )
        XCTAssertTrue(
            candidates.filter { $0.type == .phrase }
                .allSatisfy { !$0.isUserPhrase }
        )
    }

    func testProviderRejectsWrongFinalReadingAndDeduplicatesQueries() throws {
        let learning = LearningSpy()
        let exactReadings = ["ㄕㄨ", "ㄖㄨˋ"]
        learning.phraseRecordsByPronunciation[exactReadings] = [
            makePhraseRecord(id: 1, phrase: "輸入", readings: exactReadings),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )

        let candidates = try provider.candidates(
            for: "ㄖㄨˋ",
            phraseQueries: [
                makePhraseQuery(["ㄕㄨ", "ㄔㄨ"]),
                makePhraseQuery(exactReadings),
                makePhraseQuery(exactReadings),
            ]
        )

        XCTAssertEqual(
            candidates.filter { $0.type == .phrase }.map(\.text),
            ["輸入"]
        )
        XCTAssertEqual(learning.requestedPhraseReadings, [exactReadings])
    }

    func testAddUserPhraseUsesInjectedClockAndRejectsMalformedPhrase() throws {
        let learning = LearningSpy()
        let date = Date(timeIntervalSince1970: 123)
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            now: { date }
        )

        XCTAssertTrue(
            provider.addUserPhrase(
                phrase: "久空",
                pronunciationSequence: ["ㄐㄧㄡˇ", "ㄎㄨㄥ"]
            )
        )
        XCTAssertFalse(
            provider.addUserPhrase(
                phrase: "錯誤",
                pronunciationSequence: ["ASCII", "ㄨˋ"]
            )
        )
        XCTAssertEqual(learning.addedPhrases.count, 1)
        XCTAssertEqual(learning.addedPhrases.first?.phrase, "久空")
        XCTAssertEqual(
            learning.addedPhrases.first?.readings,
            ["ㄐㄧㄡˇ", "ㄎㄨㄥ"]
        )
        XCTAssertEqual(learning.addedPhrases.first?.date, date)
    }

    func testDeleteUserPhraseUsesExactValidatedIdentity() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        let readings = ["ㄐㄧㄡˇ", "ㄎㄨㄥ"]

        XCTAssertTrue(
            provider.deleteUserPhrase(
                phrase: "久空",
                pronunciationSequence: readings
            )
        )
        XCTAssertFalse(
            provider.deleteUserPhrase(
                phrase: "錯誤",
                pronunciationSequence: ["ASCII", "ㄨˋ"]
            )
        )
        XCTAssertEqual(
            learning.deletedPhrases,
            [PhraseIdentity(phrase: "久空", readings: readings)]
        )
    }

    func testDeletedBuiltInPhraseStopsAppearingAsACandidate() throws {
        let learning = LearningSpy()
        let date = Date(timeIntervalSince1970: 789)
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            now: { date }
        )
        var buffer = CompositionBuffer()
        XCTAssertTrue(
            buffer.acceptCandidate(
                Candidate(text: "冊", pronunciation: "ㄘㄜˋ"),
                reason: .implicitPassThrough
            )
        )
        let queries = buffer.phraseLookupQueries(appending: "ㄕˋ")

        let before = try provider.candidates(
            for: "ㄕˋ",
            phraseQueries: queries
        )
        XCTAssertEqual(before.first?.text, "測試")
        XCTAssertEqual(before.first?.isUserPhrase, false)

        XCTAssertTrue(
            provider.deletePhraseCandidate(
                phrase: "測試",
                pronunciationSequence: ["ㄘㄜˋ", "ㄕˋ"],
                isUserPhrase: false
            )
        )

        // A built-in phrase is not in the user's phrase store, so nothing is
        // deleted there; the suppression is what removes it.
        XCTAssertEqual(learning.deletedPhrases, [])
        XCTAssertEqual(
            learning.suppressions,
            [
                PhraseOperation(
                    phrase: "測試",
                    readings: ["ㄘㄜˋ", "ㄕˋ"],
                    date: date
                ),
            ]
        )

        let after = try provider.candidates(
            for: "ㄕˋ",
            phraseQueries: queries
        )
        XCTAssertFalse(after.contains { $0.text == "測試" })
        XCTAssertTrue(after.allSatisfy { $0.type == .character })
    }

    func testRestoringADeletedBuiltInPhraseBringsItBack() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        var buffer = CompositionBuffer()
        XCTAssertTrue(
            buffer.acceptCandidate(
                Candidate(text: "冊", pronunciation: "ㄘㄜˋ"),
                reason: .implicitPassThrough
            )
        )
        let queries = buffer.phraseLookupQueries(appending: "ㄕˋ")
        XCTAssertTrue(
            provider.deletePhraseCandidate(
                phrase: "測試",
                pronunciationSequence: ["ㄘㄜˋ", "ㄕˋ"],
                isUserPhrase: false
            )
        )

        XCTAssertTrue(
            provider.restorePhrase(
                phrase: "測試",
                pronunciationSequence: ["ㄘㄜˋ", "ㄕˋ"]
            )
        )

        XCTAssertEqual(
            learning.restorations,
            [PhraseIdentity(phrase: "測試", readings: ["ㄘㄜˋ", "ㄕˋ"])]
        )
        let candidates = try provider.candidates(
            for: "ㄕˋ",
            phraseQueries: queries
        )
        XCTAssertEqual(candidates.first?.text, "測試")
    }

    /// Removing a built-in phrase hides the dictionary's own row only, so the
    /// user can put the same text and readings back by creating it themselves.
    /// It then behaves as their own word, deletable on its own terms.
    func testARemovedBuiltInPhraseCanBeRebuiltAsAUserPhrase() throws {
        let learning = LearningSpy()
        let date = Date(timeIntervalSince1970: 500)
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            now: { date }
        )
        let readings = ["ㄘㄜˋ", "ㄕˋ"]
        var buffer = CompositionBuffer()
        XCTAssertTrue(
            buffer.acceptCandidate(
                Candidate(text: "冊", pronunciation: "ㄘㄜˋ"),
                reason: .implicitPassThrough
            )
        )
        let queries = buffer.phraseLookupQueries(appending: "ㄕˋ")
        XCTAssertTrue(
            provider.deletePhraseCandidate(
                phrase: "測試",
                pronunciationSequence: readings,
                isUserPhrase: false
            )
        )
        XCTAssertFalse(
            try provider.candidates(for: "ㄕˋ", phraseQueries: queries)
                .contains { $0.text == "測試" }
        )

        XCTAssertTrue(
            provider.addUserPhrase(
                phrase: "測試",
                pronunciationSequence: readings
            )
        )
        learning.phraseRecordsByPronunciation[readings] = [
            makePhraseRecord(id: 1, phrase: "測試", readings: readings),
        ]

        let candidates = try provider.candidates(
            for: "ㄕˋ",
            phraseQueries: queries
        )
        let rebuilt = try XCTUnwrap(candidates.first)
        XCTAssertEqual(rebuilt.text, "測試")
        XCTAssertTrue(rebuilt.isUserPhrase)
        // The dictionary's own row stays suppressed, so the rebuilt phrase is
        // offered once rather than twice.
        XCTAssertEqual(candidates.filter { $0.text == "測試" }.count, 1)
    }

    func testDeletingAPhraseCandidateAlsoRemovesTheUserAuthoredRow() throws {
        let learning = LearningSpy()
        let date = Date(timeIntervalSince1970: 42)
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            now: { date }
        )
        let readings = ["ㄘㄜˋ", "ㄕˋ"]
        learning.phraseRecordsByPronunciation[readings] = [
            makePhraseRecord(id: 1, phrase: "測試", readings: readings),
        ]

        XCTAssertTrue(
            provider.deletePhraseCandidate(
                phrase: "測試",
                pronunciationSequence: readings,
                isUserPhrase: true
            )
        )

        XCTAssertEqual(
            learning.deletedPhrases,
            [PhraseIdentity(phrase: "測試", readings: readings)]
        )
        XCTAssertEqual(
            learning.suppressions,
            [PhraseOperation(phrase: "測試", readings: readings, date: date)]
        )
    }

    func testDeletingAUserPhraseTheDictionaryNeverHadLeavesNoTombstone() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        // Not a built-in identity: 「久空」 is a built-in phrase, but only for
        // its own readings.
        let readings = ["ㄐㄧㄡˇ", "ㄎㄨㄥˋ"]

        XCTAssertTrue(
            provider.deletePhraseCandidate(
                phrase: "久空",
                pronunciationSequence: readings,
                isUserPhrase: true
            )
        )

        XCTAssertEqual(
            learning.deletedPhrases,
            [PhraseIdentity(phrase: "久空", readings: readings)]
        )
        XCTAssertEqual(learning.suppressions, [])
    }

    func testDeletingAPhraseCandidateRejectsAMalformedIdentity() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )

        XCTAssertFalse(
            provider.deletePhraseCandidate(
                phrase: "錯誤",
                pronunciationSequence: ["ASCII", "ㄨˋ"],
                isUserPhrase: false
            )
        )
        XCTAssertEqual(learning.deletedPhrases, [])
        XCTAssertEqual(learning.suppressions, [])
    }

    func testSuppressionAppliesOnlyToTheExactReadingSequence() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        learning.suppressedByReadings[["ㄘㄜˋ", "ㄕˋ"]] = ["測試"]
        var buffer = CompositionBuffer()
        for (text, reading) in [("冊", "ㄘㄜˋ"), ("士", "ㄕˋ")] {
            XCTAssertTrue(
                buffer.acceptCandidate(
                    Candidate(text: text, pronunciation: reading),
                    reason: .implicitPassThrough
                )
            )
        }

        let candidates = try provider.candidates(
            for: "ㄓㄨㄥ",
            phraseQueries: buffer.phraseLookupQueries(appending: "ㄓㄨㄥ")
        )

        // 「測試中」 is a different identity and keeps its own row.
        XCTAssertEqual(candidates.first?.text, "測試中")
    }

    func testRecordCommittedSelectionRecordsPhraseCandidate() throws {
        let learning = LearningSpy()
        let date = Date(timeIntervalSince1970: 456)
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            now: { date }
        )

        provider.recordCommittedSelection(
            Candidate(
                text: "久空",
                pronunciationSequence: ["ㄐㄧㄡˇ", "ㄎㄨㄥ"],
                type: .phrase
            ),
            reason: .returnKey
        )

        XCTAssertEqual(learning.recordedSelections, [])
        XCTAssertEqual(learning.addedPhrases.count, 1)
        XCTAssertEqual(learning.addedPhrases.first?.phrase, "久空")
        XCTAssertEqual(
            learning.addedPhrases.first?.readings,
            ["ㄐㄧㄡˇ", "ㄎㄨㄥ"]
        )
        XCTAssertEqual(learning.addedPhrases.first?.date, date)
        XCTAssertEqual(learning.recordedPhraseSelections.count, 1)
        XCTAssertEqual(learning.recordedPhraseSelections.first?.phrase, "久空")
        XCTAssertEqual(
            learning.recordedPhraseSelections.first?.readings,
            ["ㄐㄧㄡˇ", "ㄎㄨㄥ"]
        )
        XCTAssertEqual(learning.recordedPhraseSelections.first?.date, date)
    }

    func testRecordCommittedSelectionRejectsMalformedCharacterIdentity() throws {
        let learning = LearningSpy()
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning
        )
        let malformedCandidates = [
            Candidate(text: "", pronunciation: "ㄨㄛˇ"),
            Candidate(text: "我", pronunciation: ""),
            Candidate(
                text: "我",
                pronunciationSequence: ["ㄨㄛˇ", "ㄨㄛˋ"],
                type: .character
            ),
        ]

        for candidate in malformedCandidates {
            provider.recordCommittedSelection(candidate, reason: .space)
        }

        XCTAssertEqual(learning.recordedSelections, [])
    }

    func testDisabledAutomaticLearningStopsCharacterAndPhraseCounting() throws {
        let learning = LearningSpy()
        var enabled = true
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            isAutomaticLearningEnabled: { enabled }
        )

        let reasons: [CandidateCommitReason] = [
            .space,
            .returnKey,
            .number(9),
            .mouse,
            .automaticContinuation,
            .implicitPassThrough,
            .lifecycle,
            .clientHandoff,
        ]

        enabled = false
        for reason in reasons {
            provider.recordCommittedSelection(
                Candidate(text: "我", pronunciation: "ㄨㄛˇ"),
                reason: reason
            )
            provider.recordCommittedSelection(
                Candidate(
                    text: "久空",
                    pronunciationSequence: ["ㄐㄧㄡˇ", "ㄎㄨㄥ"],
                    type: .phrase
                ),
                reason: reason
            )
        }

        XCTAssertEqual(learning.recordedSelections, [])
        XCTAssertEqual(learning.recordedPhraseSelections, [])

        enabled = true
        provider.recordCommittedSelection(
            Candidate(text: "我", pronunciation: "ㄨㄛˇ"),
            reason: .space
        )

        XCTAssertEqual(
            learning.recordedSelections,
            [Selection(character: "我", pronunciation: "ㄨㄛˇ")]
        )
    }

    func testDisabledAutomaticLearningStillRanksAndAcceptsExplicitPhrases() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let learning = LearningSpy()
        learning.recordsByPronunciation["ㄐㄧㄢˋ"] = [
            "鍵": CharacterLearningRecord(
                character: "鍵",
                pronunciation: "ㄐㄧㄢˋ",
                selectionCount: 4,
                lastSelectedAt: now,
                pinned: false
            ),
        ]
        let provider = CharacterCandidateProvider(
            dictionary: try makeDictionary(),
            learning: learning,
            isAutomaticLearningEnabled: { false },
            now: { now }
        )

        let candidates = try provider.candidates(for: "ㄐㄧㄢˋ")

        XCTAssertEqual(candidates.first?.text, "鍵")
        XCTAssertTrue(
            provider.addUserPhrase(
                phrase: "久空",
                pronunciationSequence: ["ㄐㄧㄡˇ", "ㄎㄨㄥ"]
            )
        )
        XCTAssertEqual(learning.addedPhrases.count, 1)
    }

    private struct Selection: Equatable {
        let character: String
        let pronunciation: String
    }

    private struct CharacterPin: Equatable {
        let character: String
        let pronunciation: String
        let pinned: Bool
    }

    private struct PhraseOperation: Equatable {
        let phrase: String
        let readings: [String]
        let date: Date
    }

    private struct PhraseIdentity: Equatable {
        let phrase: String
        let readings: [String]
    }

    private final class LearningSpy: UserLearningProviding {
        var recordsByPronunciation: [String: [String: CharacterLearningRecord]] = [:]
        var phraseRecordsByPronunciation: [[String]: [UserPhraseRecord]] = [:]
        var recordedSelections: [Selection] = []
        var characterPins: [CharacterPin] = []
        var requestedPhraseReadings: [[String]] = []
        var addedPhrases: [PhraseOperation] = []
        var recordedPhraseSelections: [PhraseOperation] = []
        var deletedPhrases: [PhraseIdentity] = []
        var suppressedByReadings: [[String]: Set<String>] = [:]
        var suppressions: [PhraseOperation] = []
        var restorations: [PhraseIdentity] = []

        func records(
            for pronunciation: String
        ) -> [String: CharacterLearningRecord] {
            recordsByPronunciation[pronunciation] ?? [:]
        }

        func recordSelection(character: String, pronunciation: String) {
            recordedSelections.append(
                Selection(
                    character: character,
                    pronunciation: pronunciation
                )
            )
        }

        func setPinned(
            _ pinned: Bool,
            character: String,
            pronunciation: String
        ) {
            characterPins.append(
                CharacterPin(
                    character: character,
                    pronunciation: pronunciation,
                    pinned: pinned
                )
            )
        }

        func phraseRecords(
            for pronunciationSequence: [String]
        ) -> [UserPhraseRecord] {
            requestedPhraseReadings.append(pronunciationSequence)
            return phraseRecordsByPronunciation[pronunciationSequence] ?? []
        }

        func addPhrase(
            phrase: String,
            pronunciationSequence: [String],
            createdAt: Date
        ) -> Bool {
            addedPhrases.append(
                PhraseOperation(
                    phrase: phrase,
                    readings: pronunciationSequence,
                    date: createdAt
                )
            )
            return true
        }

        func recordPhraseSelection(
            phrase: String,
            pronunciationSequence: [String],
            at date: Date
        ) {
            recordedPhraseSelections.append(
                PhraseOperation(
                    phrase: phrase,
                    readings: pronunciationSequence,
                    date: date
                )
            )
        }

        func deletePhrase(
            phrase: String,
            pronunciationSequence: [String]
        ) -> Bool {
            deletedPhrases.append(
                PhraseIdentity(
                    phrase: phrase,
                    readings: pronunciationSequence
                )
            )
            return true
        }

        func suppressedPhrases(
            for pronunciationSequence: [String]
        ) -> Set<String> {
            suppressedByReadings[pronunciationSequence] ?? []
        }

        func suppressPhrase(
            phrase: String,
            pronunciationSequence: [String],
            at date: Date
        ) -> Bool {
            suppressions.append(
                PhraseOperation(
                    phrase: phrase,
                    readings: pronunciationSequence,
                    date: date
                )
            )
            suppressedByReadings[pronunciationSequence, default: []]
                .insert(phrase)
            return true
        }

        func restorePhrase(
            phrase: String,
            pronunciationSequence: [String]
        ) -> Bool {
            restorations.append(
                PhraseIdentity(
                    phrase: phrase,
                    readings: pronunciationSequence
                )
            )
            suppressedByReadings[pronunciationSequence]?.remove(phrase)
            return true
        }
    }

    private func makePhraseRecord(
        id: Int64,
        phrase: String,
        readings: [String],
        selectionCount: Int64 = 0,
        lastUsedAt: Date? = nil,
        pinned: Bool = false
    ) -> UserPhraseRecord {
        UserPhraseRecord(
            phraseID: id,
            phrase: phrase,
            pronunciationSequence: readings,
            createdAt: Date(timeIntervalSince1970: TimeInterval(id)),
            lastUsedAt: lastUsedAt,
            selectionCount: selectionCount,
            pinned: pinned
        )
    }

    /// Mirrors the counts in the report where 「測試試看」 came out as
    /// 「測試是看」.
    private func makeTestingLearning(savesTryTry: Bool) -> LearningSpy {
        let learning = LearningSpy()
        func record(
            _ character: String,
            _ pronunciation: String,
            _ count: Int64
        ) -> CharacterLearningRecord {
            CharacterLearningRecord(
                character: character,
                pronunciation: pronunciation,
                selectionCount: count,
                lastSelectedAt: Date(timeIntervalSince1970: 1_000),
                pinned: false
            )
        }
        learning.recordsByPronunciation = [
            "ㄘㄜˋ": ["冊": record("冊", "ㄘㄜˋ", 15), "測": record("測", "ㄘㄜˋ", 11)],
            "ㄕˋ": ["是": record("是", "ㄕˋ", 986), "試": record("試", "ㄕˋ", 29)],
            "ㄎㄢˋ": ["看": record("看", "ㄎㄢˋ", 333)],
        ]
        learning.phraseRecordsByPronunciation[["ㄘㄜˋ", "ㄕˋ"]] = [
            makePhraseRecord(
                id: 1,
                phrase: "測試",
                readings: ["ㄘㄜˋ", "ㄕˋ"],
                selectionCount: 155
            ),
        ]
        if savesTryTry {
            learning.phraseRecordsByPronunciation[["ㄕˋ", "ㄕˋ"]] = [
                makePhraseRecord(
                    id: 404,
                    phrase: "試試",
                    readings: ["ㄕˋ", "ㄕˋ"],
                    selectionCount: 20
                ),
            ]
        }
        return learning
    }

    /// Types each reading and accepts the inline preview the way continued
    /// typing does, finishing with the last reading's preview accepted.
    private func typeAutomatically(
        _ readings: [String],
        provider: CharacterCandidateProvider,
        startingWith initialBuffer: CompositionBuffer = CompositionBuffer()
    ) throws -> CompositionBuffer {
        var buffer = initialBuffer
        for reading in readings {
            let session = try XCTUnwrap(CandidateSession(
                pronunciation: reading,
                candidates: try provider.candidates(
                    for: reading,
                    phraseQueries: buffer.phraseLookupQueries(
                        appending: reading,
                        minimumUnitCount: 1
                    )
                )
            ))
            XCTAssertTrue(buffer.acceptCandidate(
                session.preferredCandidate,
                reason: session.commitReason(for: .implicitPassThrough)
            ))
        }
        return buffer
    }

    private func makePhraseQuery(
        _ readings: [String]
    ) -> CompositionPhraseQuery {
        CompositionPhraseQuery(
            pronunciationSequence: readings,
            existingSuffixUnitIDs: Array(
                repeating: UUID(),
                count: max(0, readings.count - 1)
            )
        )
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private var databaseURL: URL {
        repositoryRoot
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("Dictionary", isDirectory: true)
            .appendingPathComponent("JiukongZhuyin.sqlite3")
    }

    private func makeDictionary() throws -> CharacterDictionary {
        try CharacterDictionary(databaseURL: databaseURL)
    }
}
