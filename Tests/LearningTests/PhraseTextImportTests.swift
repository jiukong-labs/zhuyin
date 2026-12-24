import Foundation
import XCTest

/// Pasted text becomes user phrases without anyone typing the readings, so
/// every reading it stores has to come from stated evidence, and everything
/// short of that has to be put in front of the user.
final class PhraseTextImportTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for url in temporaryDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryDirectories.removeAll()
        try super.tearDownWithError()
    }

    // MARK: Splitting the pasted text

    func testPhrasesAreSplitOnAnyWhiteSpaceAndKeepTheirOrder() {
        XCTAssertEqual(
            PhraseTextImport.phrases(
                in: "意威廉\n曾樂行\r\n\n  張三 李四\t王五\u{3000}趙六  \n"
            ),
            ["意威廉", "曾樂行", "張三", "李四", "王五", "趙六"]
        )
    }

    func testRepeatedPhrasesAreListedOnce() {
        XCTAssertEqual(
            PhraseTextImport.phrases(in: "久空\n注音\n久空\n"),
            ["久空", "注音"]
        )
    }

    func testInvisibleScalarsAreDroppedAndTextIsComposed() {
        // A zero-width space, a byte-order mark, and an object placeholder
        // travel with pasted text but belong to no character.
        XCTAssertEqual(
            PhraseTextImport.phrases(in: "久\u{200B}空\u{FEFF}\u{FFFC}"),
            ["久空"]
        )
        // A base letter and a combining mark compose to one scalar, the
        // form every stored phrase uses.
        XCTAssertEqual(
            PhraseTextImport.phrases(in: "e\u{301}"),
            ["\u{E9}"]
        )
    }

    func testEmptyAndBlankTextHasNoPhrases() {
        XCTAssertEqual(PhraseTextImport.phrases(in: ""), [])
        XCTAssertEqual(PhraseTextImport.phrases(in: " \n\t\u{3000}\n"), [])
    }

    // MARK: Choosing a reading

    func testCharactersWithOneReadingNeedNoReview() throws {
        let entry = try resolve("意威廉")

        XCTAssertNil(entry.problem)
        XCTAssertEqual(entry.pronunciationSequence, ["ㄧˋ", "ㄨㄟ", "ㄌㄧㄢˊ"])
        XCTAssertEqual(entry.units.map(\.basis), [
            .onlyReading, .onlyReading, .onlyReading,
        ])
        XCTAssertFalse(entry.needsReview)
        XCTAssertEqual(status(of: entry), .ready)
    }

    func testAReadingFarAheadOfTheOthersIsUsedWithoutAsking() throws {
        let entry = try resolve("張威")

        XCTAssertEqual(entry.pronunciationSequence, ["ㄓㄤ", "ㄨㄟ"])
        XCTAssertEqual(entry.units[0].basis, .prevailing)
        XCTAssertEqual(entry.units[0].options, ["ㄓㄤ", "ㄓㄤˋ"])
        XCTAssertFalse(entry.needsReview)
    }

    func testCloseReadingsAreAGuessTheUserMustCheck() throws {
        let entry = try resolve("樂威")

        XCTAssertEqual(entry.pronunciationSequence, ["ㄌㄜˋ", "ㄨㄟ"])
        XCTAssertEqual(entry.units[0].basis, .guessed)
        XCTAssertEqual(entry.units[0].options, ["ㄌㄜˋ", "ㄩㄝˋ"])
        XCTAssertTrue(entry.needsReview)
        XCTAssertEqual(status(of: entry), .needsReview)
    }

    func testPrevailingNeedsEvidenceALeadAndNoDeficitInsidePhrases() {
        func reading(
            _ weight: Int64,
            phrases: Int64 = 0
        ) -> PhraseTextImportReading {
            PhraseTextImportReading(
                reading: "ㄚ",
                weight: weight,
                phraseWeight: phrases
            )
        }

        XCTAssertFalse(PhraseTextImport.prevails([]))
        XCTAssertTrue(PhraseTextImport.prevails([reading(3), reading(0)]))
        // Two selections are as likely a slip as a habit.
        XCTAssertFalse(PhraseTextImport.prevails([reading(2), reading(0)]))
        XCTAssertTrue(PhraseTextImport.prevails([reading(4), reading(1)]))
        XCTAssertFalse(PhraseTextImport.prevails([reading(7), reading(2)]))
        XCTAssertTrue(
            PhraseTextImport.prevails([reading(8), reading(2), reading(1)])
        )
        // Typed alone far more often, yet read the other way in more words.
        XCTAssertFalse(
            PhraseTextImport.prevails([
                reading(80, phrases: 1), reading(2, phrases: 2),
            ])
        )
        XCTAssertFalse(
            PhraseTextImport.prevails([reading(Int64.max), reading(Int64.max)])
        )
    }

    func testAKnownPhraseDecidesTheReadingsItCovers() throws {
        let entry = try resolve("銀行")

        XCTAssertEqual(entry.pronunciationSequence, ["ㄧㄣˊ", "ㄏㄤˊ"])
        XCTAssertEqual(entry.units[1].basis, .knownPhrase)
        // The pop-up still offers every reading, most attested first.
        XCTAssertEqual(entry.units[1].options, ["ㄒㄧㄥˊ", "ㄏㄤˊ"])
        XCTAssertFalse(entry.needsReview)
    }

    func testAKnownPhraseInsideALongerTextStillDecidesItsCharacters() throws {
        let entry = try resolve("銀行樂")

        XCTAssertEqual(entry.pronunciationSequence, ["ㄧㄣˊ", "ㄏㄤˊ", "ㄌㄜˋ"])
        XCTAssertEqual(entry.units.map(\.basis), [
            .onlyReading, .knownPhrase, .guessed,
        ])
        XCTAssertTrue(entry.needsReview)
    }

    func testTheLongestKnownPhraseWinsOverOnesInsideIt() throws {
        // 「行樂」 alone reads 行 as ㄒㄧㄥˊ, but 「銀行樂」 is known as a whole.
        let source = StubSource(
            phrases: [
                "行樂": ["ㄒㄧㄥˊ", "ㄌㄜˋ"],
                "銀行樂": ["ㄧㄣˊ", "ㄏㄤˊ", "ㄩㄝˋ"],
            ]
        )
        let entry = try resolve("銀行樂", source: source)

        XCTAssertEqual(entry.pronunciationSequence, ["ㄧㄣˊ", "ㄏㄤˊ", "ㄩㄝˋ"])
        XCTAssertFalse(entry.needsReview)
    }

    func testOverlappingKnownPhrasesOfEqualLengthPreferTheLeftmost() throws {
        let source = StubSource(
            phrases: [
                "銀行": ["ㄧㄣˊ", "ㄏㄤˊ"],
                "行樂": ["ㄒㄧㄥˊ", "ㄩㄝˋ"],
            ]
        )
        let entry = try resolve("銀行樂", source: source)

        // 「行樂」 cannot claim 行 again, so 樂 falls back to its own ranking.
        XCTAssertEqual(entry.pronunciationSequence, ["ㄧㄣˊ", "ㄏㄤˊ", "ㄌㄜˋ"])
        XCTAssertEqual(entry.units[2].basis, .guessed)
    }

    func testAKnownPhraseWithTheWrongNumberOfReadingsIsIgnored() throws {
        let source = StubSource(phrases: ["銀行": ["ㄧㄣˊ"]])
        let entry = try resolve("銀行", source: source)

        XCTAssertEqual(entry.pronunciationSequence, ["ㄧㄣˊ", "ㄒㄧㄥˊ"])
        XCTAssertEqual(entry.units[1].basis, .guessed)
    }

    func testAKnownReadingTheCharacterDoesNotListBecomesAnOption() throws {
        let source = StubSource(phrases: ["威廉": ["ㄨㄟ", "˙ㄌㄧㄢ"]])
        let entry = try resolve("威廉", source: source)

        XCTAssertEqual(entry.pronunciationSequence, ["ㄨㄟ", "˙ㄌㄧㄢ"])
        XCTAssertEqual(entry.units[1].options, ["ㄌㄧㄢˊ", "˙ㄌㄧㄢ"])
        XCTAssertEqual(entry.units[1].basis, .knownPhrase)
        XCTAssertNotNil(entry.sharedPhrase)
    }

    func testAPhraseLongerThanTheSpanLimitIsStillLookedUpWhole() throws {
        let text = String(repeating: "意威廉", count: 4)
        XCTAssertGreaterThan(
            text.count,
            PhraseTextImport.maximumKnownSpanLength
        )
        let readings = Array(
            repeating: ["ㄧˋ", "ㄨㄟ", "˙ㄌㄧㄢ"],
            count: 4
        ).flatMap { $0 }
        let entry = try resolve(
            text,
            source: StubSource(phrases: [text: readings])
        )

        XCTAssertEqual(entry.pronunciationSequence, readings)
    }

    // MARK: What cannot become a phrase

    func testASingleCharacterIsNotAPhrase() throws {
        let entry = try resolve("意")

        XCTAssertEqual(entry.problem, .tooShort)
        XCTAssertTrue(entry.units.isEmpty)
        XCTAssertNil(entry.sharedPhrase)
        XCTAssertNil(entry.identity)
        XCTAssertEqual(status(of: entry), .rejected(.tooShort))
    }

    func testOneReadingWithPunctuationIsAPhrase() throws {
        let entry = try resolve("嗎？")

        XCTAssertNil(entry.problem)
        XCTAssertEqual(entry.pronunciationSequence, ["˙ㄇㄚ"])
        XCTAssertEqual(entry.units.map(\.basis), [.onlyReading, .punctuation])
        XCTAssertEqual(entry.units[1].options, [])
        XCTAssertNil(entry.units[1].reading)
        XCTAssertEqual(
            entry.sharedPhrase,
            SharedPhrase(phrase: "嗎？", readings: ["˙ㄇㄚ"], unitPattern: "RP")
        )
    }

    func testPunctuationAloneIsNotAPhrase() throws {
        XCTAssertEqual(try resolve("？！").problem, .tooShort)
    }

    func testCharactersWithoutAReadingAreNamedOnceInOrder() throws {
        let entry = try resolve("AI助A理")

        XCTAssertEqual(entry.problem, .unreadable(["A", "I", "助", "理"]))
        XCTAssertEqual(
            status(of: entry),
            .rejected(.unreadable(["A", "I", "助", "理"]))
        )
    }

    func testAPhraseTooLongToStoreIsRejected() throws {
        let source = StubSource()
        let longest = String(
            repeating: "意",
            count: PhraseOutputPattern.maximumUnitCount
        )
        let entries = try PhraseTextImport.entries(
            for: [longest, longest + "意"],
            source: source
        )

        XCTAssertNil(entries[0].problem)
        XCTAssertEqual(
            entries[0].pronunciationSequence.count,
            PhraseOutputPattern.maximumUnitCount
        )
        XCTAssertNotNil(entries[0].sharedPhrase)
        XCTAssertEqual(entries[1].problem, .tooLong)
    }

    func testASourceFailureIsReported() {
        struct Failure: Error {}
        var source = StubSource()
        source.failure = Failure()

        XCTAssertThrowsError(
            try PhraseTextImport.entries(for: ["意威"], source: source)
        )
    }

    // MARK: The user's picks

    func testChoosingAReadingConfirmsThatCharacter() throws {
        var entry = try resolve("樂行")
        XCTAssertEqual(entry.units.map(\.basis), [.guessed, .guessed])

        XCTAssertTrue(entry.choose("ㄩㄝˋ", forUnitAt: 0))
        XCTAssertEqual(entry.pronunciationSequence, ["ㄩㄝˋ", "ㄒㄧㄥˊ"])
        XCTAssertEqual(entry.units[0].basis, .chosen)
        // The other character is still a guess.
        XCTAssertTrue(entry.needsReview)

        // Picking the reading already shown confirms it.
        XCTAssertTrue(entry.choose("ㄒㄧㄥˊ", forUnitAt: 1))
        XCTAssertEqual(entry.pronunciationSequence, ["ㄩㄝˋ", "ㄒㄧㄥˊ"])
        XCTAssertFalse(entry.needsReview)
        XCTAssertEqual(status(of: entry), .ready)
    }

    func testChoosingRejectsWhatTheCharacterCannotRead() throws {
        var entry = try resolve("樂？")
        let before = entry

        XCTAssertFalse(entry.choose("ㄏㄤˊ", forUnitAt: 0))
        XCTAssertFalse(entry.choose("ㄌㄜˋ", forUnitAt: 1), "punctuation")
        XCTAssertFalse(entry.choose("ㄌㄜˋ", forUnitAt: 2))
        XCTAssertFalse(entry.choose("ㄌㄜˋ", forUnitAt: -1))
        XCTAssertEqual(entry, before)

        var rejected = try resolve("意")
        XCTAssertFalse(rejected.choose("ㄧˋ", forUnitAt: 0))
    }

    // MARK: What a confirmation saves

    func testAPhraseAlreadyKeptUnderTheSameReadingsIsNotSavedAgain() throws {
        let entries = try PhraseTextImport.entries(
            for: ["意威廉", "樂行", "意", "張威"],
            source: StubSource()
        )
        let existing: Set<PhraseTextImportIdentity> = [
            PhraseTextImportIdentity(
                phrase: "意威廉",
                readings: ["ㄧˋ", "ㄨㄟ", "ㄌㄧㄢˊ"]
            ),
            // The same text under other readings is a different phrase.
            PhraseTextImportIdentity(
                phrase: "樂行",
                readings: ["ㄩㄝˋ", "ㄏㄤˊ"]
            ),
        ]

        XCTAssertEqual(
            entries.map { PhraseTextImport.status(of: $0, existing: existing) },
            [.existing, .needsReview, .rejected(.tooShort), .ready]
        )
        XCTAssertEqual(
            PhraseTextImport.summary(of: entries, existing: existing),
            PhraseTextImportSummary(
                addable: 2,
                needsReview: 1,
                existing: 1,
                rejected: 1
            )
        )
        XCTAssertEqual(
            PhraseTextImport.phrasesToSave(from: entries, existing: existing),
            [
                SharedPhrase(
                    phrase: "樂行",
                    readings: ["ㄌㄜˋ", "ㄒㄧㄥˊ"],
                    unitPattern: "RR"
                ),
                SharedPhrase(
                    phrase: "張威",
                    readings: ["ㄓㄤ", "ㄨㄟ"],
                    unitPattern: "RR"
                ),
            ]
        )
    }

    func testPickingTheReadingsOfAnExistingPhraseMakesItExisting() throws {
        var entry = try resolve("樂行")
        let existing: Set<PhraseTextImportIdentity> = [
            PhraseTextImportIdentity(
                phrase: "樂行",
                readings: ["ㄩㄝˋ", "ㄏㄤˊ"]
            ),
        ]
        XCTAssertEqual(
            PhraseTextImport.status(of: entry, existing: existing),
            .needsReview
        )

        entry.choose("ㄩㄝˋ", forUnitAt: 0)
        entry.choose("ㄏㄤˊ", forUnitAt: 1)

        XCTAssertEqual(
            PhraseTextImport.status(of: entry, existing: existing),
            .existing
        )
        XCTAssertEqual(
            PhraseTextImport.phrasesToSave(from: [entry], existing: existing),
            []
        )
    }

    func testEverySavedPhrasePassesTheUserPhraseValidator() throws {
        let entries = try PhraseTextImport.entries(
            for: ["意威廉", "嗎？", "銀行樂", "張威"],
            source: StubSource()
        )

        for shared in PhraseTextImport.phrasesToSave(
            from: entries,
            existing: []
        ) {
            let pattern = try XCTUnwrap(
                shared.unitPattern.flatMap(PhraseOutputPattern.init(rawValue:))
            )
            let identity = try UserPhraseValidator.validate(
                phrase: shared.phrase,
                pronunciationSequence: shared.readings,
                outputPattern: pattern
            )
            XCTAssertEqual(identity.phrase, shared.phrase)
            XCTAssertEqual(identity.pronunciationSequence, shared.readings)
        }
    }

    func testConfirmedPhrasesBecomeOrdinaryUserPhrasesOnce() throws {
        let store = try makeStore()
        let phrases = ["意威廉", "嗎？", "樂行", "意"]
        let source = StubSource()

        let saved = PhraseTextImport.phrasesToSave(
            from: try PhraseTextImport.entries(for: phrases, source: source),
            existing: []
        )
        XCTAssertEqual(saved.map(\.phrase), ["意威廉", "嗎？", "樂行"])
        // The same merge the settings window saves through.
        let summary = try store.merge(
            PhraseSharePack(
                exportedAt: 500_000,
                phrases: saved,
                removedBuiltInPhrases: []
            ).archive(
                importedAt: Date(timeIntervalSince1970: 500),
                includesRemovals: false
            )
        )
        XCTAssertEqual(summary.mergedPhrases, 3)

        // Typing the readings now finds the phrase, as new as one made with
        // the Shift range: never used, not pinned.
        let stored = try XCTUnwrap(
            try store.phraseRecords(for: ["ㄧˋ", "ㄨㄟ", "ㄌㄧㄢˊ"]).first
        )
        XCTAssertEqual(stored.phrase, "意威廉")
        XCTAssertEqual(stored.selectionCount, 0)
        XCTAssertFalse(stored.pinned)
        XCTAssertNil(stored.lastUsedAt)
        XCTAssertEqual(stored.createdAt, Date(timeIntervalSince1970: 500))
        XCTAssertEqual(
            try store.phraseRecords(for: ["˙ㄇㄚ"]).map(\.outputPattern.rawValue),
            ["RP"]
        )

        // Pasting the same text again finds everything already kept.
        let records = try store.allPhraseRecords()
        XCTAssertEqual(records.count, 3)
        let existing = Set(
            records.map {
                PhraseTextImportIdentity(
                    phrase: $0.phrase,
                    readings: $0.pronunciationSequence
                )
            }
        )
        let again = try PhraseTextImport.entries(for: phrases, source: source)
        XCTAssertEqual(
            again.map { PhraseTextImport.status(of: $0, existing: existing) },
            [.existing, .existing, .existing, .rejected(.tooShort)]
        )
        XCTAssertEqual(
            PhraseTextImport.phrasesToSave(from: again, existing: existing),
            []
        )
    }

    // MARK: The bundled dictionary

    func testDictionaryReadingKeysDecodeBackToTheirReadings() throws {
        let readings = ["ㄧㄣˊ", "ㄏㄤˊ", "˙ㄉㄜ"]
        let key = try XCTUnwrap(
            DictionaryPronunciationSequenceKey.encode(readings)
        )

        XCTAssertEqual(DictionaryPronunciationSequenceKey.decode(key), readings)
        for malformed in [
            "", "v1|", "v2|3:ㄧ", "v1|3ㄧ", "v1|0:", "v1|9:ㄧ", "v1|3:abc",
            "v1|+3:ㄧ", "v1|1000:ㄧ",
        ] {
            XCTAssertNil(
                DictionaryPronunciationSequenceKey.decode(malformed),
                malformed
            )
        }
    }

    func testBundledDictionaryListsEveryReadingWithItsEvidence() throws {
        let dictionary = try makeDictionary()

        XCTAssertEqual(
            try dictionary.readingEntries(for: "意").map(\.pronunciation),
            ["ㄧˋ"]
        )
        let readings = try dictionary.readingEntries(for: "行")
        XCTAssertEqual(
            readings.map(\.pronunciation),
            try dictionary.pronunciations(for: "行")
        )
        let walking = try XCTUnwrap(
            readings.first { $0.pronunciation == "ㄒㄧㄥˊ" }
        )
        let rare = try XCTUnwrap(
            readings.first { $0.pronunciation == "ㄒㄧㄥˋ" }
        )
        XCTAssertGreaterThan(walking.firstPartyPhraseCount, 0)
        XCTAssertGreaterThan(
            walking.firstPartyPhraseCount + walking.defaultSelectionCount,
            rare.firstPartyPhraseCount + rare.defaultSelectionCount
        )
        XCTAssertEqual(try dictionary.readingEntries(for: "A"), [])
    }

    func testBundledDictionaryAnswersPhraseReadingsByText() throws {
        let dictionary = try makeDictionary()

        XCTAssertEqual(
            try dictionary.phraseReadings(
                forTexts: ["銀行", "測試", "這不是內建詞喔"]
            ),
            ["銀行": ["ㄧㄣˊ", "ㄏㄤˊ"], "測試": ["ㄘㄜˋ", "ㄕˋ"]]
        )
        XCTAssertEqual(try dictionary.phraseReadings(forTexts: []), [:])
    }

    func testBundledSourceResolvesPastedNamesAndWords() throws {
        let source = BundledPhraseTextImportSource(
            dictionary: try makeDictionary(),
            characterRecords: [],
            customReadings: [],
            userPhrases: []
        )
        let entries = try PhraseTextImport.entries(
            for: ["意威廉", "銀行帳戶", "曾樂行", "AI"],
            source: source
        )

        XCTAssertEqual(
            entries[0].pronunciationSequence,
            ["ㄧˋ", "ㄨㄟ", "ㄌㄧㄢˊ"]
        )
        XCTAssertFalse(entries[0].needsReview)
        // 行 is read ㄏㄤˊ because the dictionary knows 「銀行」.
        XCTAssertEqual(
            entries[1].pronunciationSequence,
            ["ㄧㄣˊ", "ㄏㄤˊ", "ㄓㄤˋ", "ㄏㄨˋ"]
        )
        XCTAssertFalse(entries[1].needsReview)
        XCTAssertTrue(entries[2].needsReview)
        XCTAssertEqual(entries[3].problem, .unreadable(["A", "I"]))
    }

    func testBundledSourceLearnsFromHowTheUserTypes() throws {
        let dictionary = try makeDictionary()
        func firstReading(
            selections: Int64
        ) throws -> PhraseTextImportReading {
            let source = BundledPhraseTextImportSource(
                dictionary: dictionary,
                characterRecords: selections > 0
                    ? [
                        CharacterLearningRecord(
                            character: "行",
                            pronunciation: "ㄏㄤˋ",
                            selectionCount: selections,
                            lastSelectedAt: nil,
                            pinned: false
                        ),
                    ]
                    : [],
                customReadings: [],
                userPhrases: []
            )
            return try XCTUnwrap(try source.readings(for: "行").first)
        }

        XCTAssertEqual(try firstReading(selections: 0).reading, "ㄒㄧㄥˊ")
        // A reading the user picks far more than the dictionary expects
        // becomes the first offered.
        let learned = try firstReading(selections: 100_000)
        XCTAssertEqual(learned.reading, "ㄏㄤˋ")
        XCTAssertGreaterThanOrEqual(learned.weight, 100_000)
    }

    func testBundledSourceOffersCustomReadingsAndPrefersTheUsersPhrases() throws {
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let source = BundledPhraseTextImportSource(
            dictionary: try makeDictionary(),
            characterRecords: [],
            customReadings: [
                CustomReadingRecord(
                    character: "意",
                    pronunciation: "ㄧ",
                    createdAt: created,
                    updatedAt: created
                ),
            ],
            userPhrases: [
                UserPhraseRecord(
                    phraseID: 1,
                    phrase: "銀行",
                    pronunciationSequence: ["ㄧㄣˊ", "ㄒㄧㄥˊ"],
                    createdAt: created,
                    lastUsedAt: nil,
                    selectionCount: 1,
                    pinned: false
                ),
                UserPhraseRecord(
                    phraseID: 2,
                    phrase: "銀行",
                    pronunciationSequence: ["ㄧㄣˊ", "ㄏㄤˋ"],
                    createdAt: created,
                    lastUsedAt: nil,
                    selectionCount: 9,
                    pinned: false
                ),
            ]
        )

        XCTAssertEqual(
            try source.readings(for: "意").map(\.reading),
            ["ㄧˋ", "ㄧ"]
        )
        // The user's own phrase, in the reading they use most, outranks the
        // dictionary's 「銀行」.
        XCTAssertEqual(
            try source.phraseReadings(forTexts: ["銀行", "測試"]),
            ["銀行": ["ㄧㄣˊ", "ㄏㄤˋ"], "測試": ["ㄘㄜˋ", "ㄕˋ"]]
        )
    }

    // MARK: Helpers

    private func resolve(
        _ phrase: String,
        source: StubSource = StubSource()
    ) throws -> PhraseTextImportEntry {
        try XCTUnwrap(
            try PhraseTextImport.entries(for: [phrase], source: source).first
        )
    }

    private func status(
        of entry: PhraseTextImportEntry
    ) -> PhraseTextImportStatus {
        PhraseTextImport.status(of: entry, existing: [])
    }

    private func makeStore() throws -> UserLearningStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: false
        )
        temporaryDirectories.append(root)
        return try UserLearningStore(
            location: UserDataLocation(applicationSupportRootURL: root)
        )
    }

    private func makeDictionary() throws -> CharacterDictionary {
        try CharacterDictionary(
            databaseURL: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources", isDirectory: true)
                .appendingPathComponent("Dictionary", isDirectory: true)
                .appendingPathComponent("JiukongZhuyin.sqlite3")
        )
    }
}

/// A dozen characters with fixed evidence, so the rules are tested without
/// depending on what the bundled lexicon happens to hold.
private struct StubSource: PhraseTextImportReadingSource {
    /// Readings by character as (reading, weight, weight inside phrases),
    /// most attested first.
    var characters: [String: [(String, Int64, Int64)]] = [
        "意": [("ㄧˋ", 30, 30)],
        "威": [("ㄨㄟ", 1, 1)],
        "廉": [("ㄌㄧㄢˊ", 0, 0)],
        "銀": [("ㄧㄣˊ", 5, 5)],
        "嗎": [("˙ㄇㄚ", 9, 8)],
        "張": [("ㄓㄤ", 13, 3), ("ㄓㄤˋ", 1, 0)],
        "樂": [("ㄌㄜˋ", 10, 10), ("ㄩㄝˋ", 6, 6)],
        "行": [("ㄒㄧㄥˊ", 57, 46), ("ㄏㄤˊ", 20, 9)],
    ]
    var phrases: [String: [String]] = ["銀行": ["ㄧㄣˊ", "ㄏㄤˊ"]]
    var failure: Error?

    func readings(
        for character: String
    ) throws -> [PhraseTextImportReading] {
        if let failure {
            throw failure
        }
        return (characters[character] ?? []).map {
            PhraseTextImportReading(
                reading: $0.0,
                weight: $0.1,
                phraseWeight: $0.2
            )
        }
    }

    func phraseReadings(
        forTexts texts: Set<String>
    ) throws -> [String: [String]] {
        if let failure {
            throw failure
        }
        return phrases.filter { texts.contains($0.key) }
    }
}
