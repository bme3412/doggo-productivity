import Foundation

#if DEBUG
@testable import DoggoCore

@main
enum DoggoSelfTestRunner {
    private static var passed = 0
    private static var failed = 0

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL [line \(line)]: \(message)\n", stderr)
        }
    }

    private static func withTempDirectory(_ body: (URL) throws -> Void) rethrows {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DoggoSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @MainActor
    static func main() async {
        testURLSafety()
        testTranscriptParagraphs()
        testLibraryStoreAndFTS()
        testDailyTodosPersistenceAndRollover()
        testCalendarEventsAndParsing()
        testDogAppearancePhotoStorage()
        testActivityAndVisitTracking()
        testGoalReminderSchedule()
        testDistractionRedirectSafety()

        print("DoggoSelfTest: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    private static func testURLSafety() {
        expect(GoalLink.normalizeURL("https://example.com/path")?.absoluteString == "https://example.com/path",
               "normalizeURL accepts valid https URL")
        expect(GoalLink.normalizeURL("example.com/docs")?.absoluteString == "https://example.com/docs",
               "normalizeURL upgrades bare host to https")
        expect(GoalLink.normalizeURL("file:///etc/passwd") == nil,
               "normalizeURL rejects file:// scheme")
        expect(GoalLink.normalizeURL("javascript:alert(1)") == nil,
               "normalizeURL rejects javascript: scheme")
        expect(GoalLink.normalizeURL("ssh://host.example.com") == nil,
               "normalizeURL rejects ssh:// scheme")
        expect(GoalLink.normalizeURL("https://user:pass@example.com") == nil,
               "normalizeURL rejects embedded credentials")
        expect(GoalLink.normalizeURL("http://example.com", requireHTTPS: true) == nil,
               "normalizeURL rejects cleartext http when requireHTTPS is true")
        expect(GoalLink.normalizeURL("https://example.com", requireHTTPS: true) != nil,
               "normalizeURL accepts https when requireHTTPS is true")
    }

    private static func testTranscriptParagraphs() {
        expect(TranscriptParagraphs.endsWithSentencePunctuation("Hello world."),
               "ASCII period ends sentence")
        expect(TranscriptParagraphs.endsWithSentencePunctuation("She said \"done.\""),
               "Quoted ASCII period ends sentence")
        expect(TranscriptParagraphs.endsWithSentencePunctuation("Really?”"),
               "Curly-quoted question mark ends sentence")
        expect(TranscriptParagraphs.endsWithSentencePunctuation("完了しました。"),
               "CJK full stop ends sentence")
        expect(TranscriptParagraphs.endsWithSentencePunctuation("本当ですか？』"),
               "Bracketed CJK question mark ends sentence")
        expect(!TranscriptParagraphs.endsWithSentencePunctuation("continuing clause,"),
               "Comma does not end sentence")

        let captions = """
        0:00 First sentence ends cleanly.
        0:05 Second sentence continues.
        """
        let parsed = TranscriptParagraphs(source: captions, chapters: [])
        expect(!parsed.blocks.isEmpty, "Timed captions produce paragraph blocks")
        expect(parsed.cues.count == 2, "Timed captions preserve cue timestamps")
    }

    @MainActor
    private static func testLibraryStoreAndFTS() {
        expect(LibraryStore.ftsQuery("AI") == "\"ai\"*", "2-letter acronym AI is searchable")
        expect(LibraryStore.ftsQuery("ML Go UI") == "\"ml\"* OR \"go\"* OR \"ui\"*",
               "2-letter technical tokens remain searchable")
        expect(LibraryStore.ftsQuery("in on at to") == nil,
               "2-letter English stopwords are filtered")

        withTempDirectory { dir in
            let dbURL = dir.appendingPathComponent("library.sqlite")
            let store = LibraryStore(url: dbURL)
            expect(store.storageError == nil, "Fresh LibraryStore has no storageError")

            var record = TranscriptRecord(
                title: "Building AI Agents in Go",
                source: "https://example.com/talk",
                sourceType: "talk",
                summary: "Practical patterns for tool calling and memory.",
                category: "Engineering",
                subcategory: "Systems",
                keyIdeas: ["Tool schemas", "Low-latency loops"],
                chapters: [],
                todos: ["Draft schema", "Benchmark latency"],
                wordCount: 11,
                rawText: "We discuss AI agents written in Go with low latency."
            )
            let insertedID = store.insert(record)
            expect(insertedID != nil, "LibraryStore.insert succeeds")
            expect(store.records.count == 1, "In-memory records updated on insert")
            expect(store.categories.count == 1, "In-memory categories updated on insert")

            if let id = insertedID {
                let aiMatches = store.searchIDs("AI")
                expect(aiMatches == [id], "FTS5 search finds 2-letter term AI")

                record.id = id
                record.doneTodos = ["Draft schema"]
                expect(store.update(record), "LibraryStore.update succeeds")
                expect(store.records.first?.doneTodos == ["Draft schema"],
                       "In-memory record patched on update")

                expect(store.delete(id: id), "LibraryStore.delete succeeds")
                expect(store.records.isEmpty, "In-memory records emptied on delete")
            }
        }
    }

    @MainActor
    private static func testDailyTodosPersistenceAndRollover() {
        withTempDirectory { dir in
            let file = dir.appendingPathComponent("todos.json")
            let store = DailyTodos(file: file)
            store.add("Ship P3 tests")
            expect(store.items.count == 1, "DailyTodos.add appends item")
            expect(store.storageError == nil, "DailyTodos saves without error")

            let reloaded = DailyTodos(file: file)
            expect(reloaded.items.count == 1 && reloaded.items[0].title == "Ship P3 tests",
                   "DailyTodos reloads saved items")

            // Corrupt JSON must not be overwritten.
            let corruptFile = dir.appendingPathComponent("corrupt-todos.json")
            try? Data("{not valid json".utf8).write(to: corruptFile)
            let corruptStore = DailyTodos(file: corruptFile)
            expect(corruptStore.storageError != nil, "DailyTodos surfaces storageError on corrupt file")
            corruptStore.add("Should not wipe")
            let rawAfter = try? String(contentsOf: corruptFile, encoding: .utf8)
            expect(rawAfter == "{not valid json", "DailyTodos refuses to overwrite corrupt file")
        }
    }

    @MainActor
    private static func testCalendarEventsAndParsing() {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: Date())
        let parsed = CalendarSync.parseTitleAndTime("2:30pm Design review", on: day)
        expect(parsed.title == "Design review", "parseTitleAndTime extracts title")
        expect(parsed.start != nil, "parseTitleAndTime parses time prefix")
        if let start = parsed.start {
            let comps = calendar.dateComponents([.hour, .minute], from: start)
            expect(comps.hour == 14 && comps.minute == 30, "parseTitleAndTime parses 2:30pm as 14:30")
        }

        withTempDirectory { dir in
            let file = dir.appendingPathComponent("events.json")
            let store = CalendarEvents(file: file)
            store.add("Standup", on: day)
            expect(store.hasEvent(on: day), "CalendarEvents indexed lookup finds added event")
            expect(store.events(on: day).count == 1, "CalendarEvents.events(on:) returns added event")

            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) {
                store.rollDayIfNeeded(now: tomorrow)
                expect(calendar.isDate(store.selected, inSameDayAs: tomorrow),
                       "CalendarEvents.rollDayIfNeeded advances selected day at midnight")
            }

            let corruptFile = dir.appendingPathComponent("corrupt-events.json")
            try? Data("corrupt".utf8).write(to: corruptFile)
            let corruptStore = CalendarEvents(file: corruptFile)
            expect(corruptStore.storageError != nil, "CalendarEvents surfaces storageError on corrupt file")
            corruptStore.add("Should not wipe", on: day)
            let rawAfter = try? String(contentsOf: corruptFile, encoding: .utf8)
            expect(rawAfter == "corrupt", "CalendarEvents refuses to overwrite corrupt file")
        }
    }

    @MainActor
    private static func testDogAppearancePhotoStorage() {
        withTempDirectory { dir in
            let file = dir.appendingPathComponent("my-dogs.json")
            let store = DogAppearance(file: file)
            let sampleBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03])
            let profile = DogProfile(name: "Milo", look: DogLook(), referencePhoto: sampleBytes)
            expect(store.add([profile]), "DogAppearance.add persists custom dog")

            let photoURL = dir.appendingPathComponent("dogs/\(profile.id.uuidString).jpg")
            expect(FileManager.default.fileExists(atPath: photoURL.path),
                   "Reference photo is written to dogs/<id>.jpg")
            let jsonText = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            expect(!jsonText.contains(sampleBytes.base64EncodedString()),
                   "my-dogs.json omits inline base64 referencePhoto")

            let reloaded = DogAppearance(file: file)
            expect(reloaded.profiles.first?.referencePhoto == sampleBytes,
                   "DogAppearance reloads photo bytes from standalone file")

            expect(reloaded.remove(profile.id), "DogAppearance.remove succeeds")
            expect(!FileManager.default.fileExists(atPath: photoURL.path),
                   "DogAppearance.remove deletes standalone photo file")
        }
    }

    @MainActor
    private static func testActivityAndVisitTracking() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        if let sampleDate = calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 10)) {
            expect(ActivityTracker.dayString(sampleDate) == "2026-03-07",
                   "dayString formats zero-padded yyyy-MM-dd")
        }

        var session = SiteVisitSession()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        expect(session.observe("reddit.com", at: t0, maximumGap: 15), "First visit counts")
        expect(!session.observe("reddit.com", at: t0.addingTimeInterval(5), maximumGap: 15),
               "Continuous tick does not double-count visit")
        session.leave()
        expect(!session.observe("reddit.com", at: t0.addingTimeInterval(60), maximumGap: 15, reentryWindow: 120),
               "Quick return within reentryWindow continues visit")
        session.leave()
        expect(session.observe("reddit.com", at: t0.addingTimeInterval(300), maximumGap: 15, reentryWindow: 120),
               "Return after reentryWindow counts as a new visit")
    }

    private static func testGoalReminderSchedule() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let schedule = GoalReminderSchedule()
        // Wednesday 18:00 UTC -> 3 hours remaining until 21:00
        let wedEvening = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 18, minute: 0))!
        let remaining = schedule.timeRemaining(at: wedEvening, calendar: calendar)
        expect(remaining == 3 * 3600, "GoalReminderSchedule computes 3h remaining on weekday evening")

        // Wednesday 14:00 UTC -> outside weekday 17:00-21:00 window
        let wedAfternoon = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 14, minute: 0))!
        expect(schedule.timeRemaining(at: wedAfternoon, calendar: calendar) == nil,
               "GoalReminderSchedule returns nil outside weekday window")
    }

    private static func testDistractionRedirectSafety() {
        let now = Date()
        let event = DistractionThresholdEvent(
            trigger: .visits,
            host: "reddit.com",
            currentSiteVisits: 3,
            currentSiteSeconds: 300,
            totalVisits: 3,
            totalSeconds: 300,
            date: now,
            isDemo: true
        )
        let local = DistractionRedirectEngine.localSuggestion(
            event: event,
            plans: [],
            pinnedStep: nil,
            transcripts: [],
            recentKeys: []
        )
        if case .url(let url) = local.link.destination {
            expect(GoalLink.isSafeWebURL(url, requireHTTPS: true),
                   "Local redirect starter uses safe HTTPS URL")
            let host = (url.host ?? "").lowercased()
            expect(host != "youtube.com" && host != "www.youtube.com",
                   "Local redirect starter does not send users to youtube.com")
        }
    }
}
#else
@main
enum DoggoSelfTestRunner {
    static func main() {
        print("Run tests in debug mode: swift run DoggoSelfTest")
    }
}
#endif
