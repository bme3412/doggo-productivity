import Foundation

#if DEBUG
@testable import DoggoCore
import PDFKit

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
        testPhoneTranscriptLinksAndCleanup()
        testLibraryStoreAndFTS()
        await testLibraryPhoneSync()
        testDailyTodosPersistenceAndRollover()
        testCalendarEventsAndParsing()
        testCalendarMonthAndEventCoverage()
        testDogAppearancePhotoStorage()
        testActivityAndVisitTracking()
        testGoalReminderSchedule()
        testDistractionRedirectSafety()
        testTodaySourcesAndCompletion()
        testMeetingAwareWalks()
        testGoalTimeWindows()
        testDogTricks()
        testDogRoamingTargets()
        testFetchThrows()
        testContextSignals()
        testSeasonalOutfitsAndSounds()

        print("DoggoSelfTest: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    @MainActor
    private static func testLibraryPhoneSync() async {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("DoggoPhoneSync-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: directory) }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let database = directory.appendingPathComponent("library.sqlite")
            let sync = LibraryPhoneSync(databaseURL: database)
            let store = LibraryStore(url: database, onSave: sync.refresh)
            var record = TranscriptRecord(title: "Initial item", source: "", sourceType: "talk",
                                          summary: "Reading summary", category: "Test", subcategory: "",
                                          keyIdeas: [], chapters: [Chapter(title: "Notebook examples", start: "", summary: "")],
                                          todos: [], wordCount: 3)
            record.rawText = "This transcript is searchable."
            guard let initialID = store.insert(record) else {
                expect(false, "Phone sync fixture saved before enabling")
                return
            }
            expect(sync.status == .off && sync.folder == nil, "Phone sync starts disabled")
            expect(sync.enable(in: directory), "Phone sync remembers the selected folder")

            func waitForUpdate() async -> LibraryPhoneSync.Status {
                for _ in 0..<200 where sync.status == .updating {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                if case .failed(let error) = sync.status { print("Phone sync fixture: \(error)") }
                return sync.status
            }

            let seeded = await waitForUpdate()
            expect(seeded == .updated(1), "Phone sync exports existing items on setup")
            guard let folder = sync.folder else { return }
            let firstPDF = folder.appendingPathComponent("Initial item (\(initialID)).pdf")
            let initialPDFText = PDFDocument(url: firstPDF)?.string ?? ""
            expect(initialPDFText.contains("Reading summary") && initialPDFText.contains("This transcript is searchable."),
                   "Phone PDF contains the overview and selectable transcript text")

            let unrelated = folder.appendingPathComponent("Unrelated.txt")
            try Data("Keep this file".utf8).write(to: unrelated)
            record.title = "New item"
            guard let newID = store.insert(record) else {
                expect(false, "Phone sync fixture saves a new item")
                return
            }
            let highlight = TranscriptHighlight(id: UUID(), part: .summary, range: NSRange(location: 0, length: 7),
                                                text: "A saved highlight")
            expect(store.addHighlight(highlight, to: initialID), "Phone sync fixture saves a highlight")
            let updated = await waitForUpdate()
            expect(updated == .updated(2), "New saves automatically trigger a phone sync")
            let newPDF = folder.appendingPathComponent("New item (\(newID)).pdf")
            expect(PDFDocument(url: newPDF)?.string?.contains("New item") == true, "The new item gets its own PDF")
            expect(PDFDocument(url: firstPDF)?.string?.contains("A saved highlight") == true,
                   "Saving a highlight refreshes its existing PDF")

            let otherPDF = try Data(contentsOf: newPDF)
            let edition = LibraryReadingEdition(blocks: [
                .heading(text: "Python notebook", chapter: "Notebook examples"),
                .code(label: "Python", text: "def sample():\n    return \"um, uh\""),
                .table(caption: "Results", headers: ["Field", "Value"], rows: [["Status", "Complete", "Extra cell"]]),
                .figure(caption: "Notebook flow", flows: [
                    .init(label: nil, steps: [.init(title: "Run the cell", detail: "Read its result.")], loopNote: nil)
                ])
            ])
            let editionURL = LibraryReadingEdition.url(for: initialID, rawText: record.rawText, in: directory)
            try fm.createDirectory(at: editionURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(edition).write(to: editionURL, options: .atomic)
            sync.refresh()
            let editionStatus = await waitForUpdate()
            expect(editionStatus == .updated(2), "Phone sync picks up a prepared reading edition")
            let formatted = PDFDocument(url: firstPDF)
            let formattedText = formatted?.string ?? ""
            expect(formattedText.contains("return \"um, uh\"") && formattedText.contains("Complete")
                       && formattedText.contains("Run the cell"), "Code, figure labels, and table cells are selectable")
            expect(formattedText.contains("Extra cell"), "Table values beyond the headers are kept")
            let cover = formatted?.page(at: 0)
            let untimedChapter = cover?.annotations.first { annotation in
                cover?.selection(for: annotation.bounds)?.string?.contains("Notebook examples") == true
            }
            let chapterDestination = untimedChapter?.destination ?? (untimedChapter?.action as? PDFActionGoTo)?.destination
            expect(chapterDestination?.page?.string?.contains("Python notebook") == true,
                   "A chapter in a reading edition can link to its heading without a timestamp")
            let refreshedOtherPDF = try Data(contentsOf: newPDF)
            expect(otherPDF == refreshedOtherPDF, "A reading edition changes only the matching saved item")

            try Data("not a reading edition".utf8).write(to: editionURL, options: .atomic)
            sync.refresh()
            let corruptStatus = await waitForUpdate()
            let fallbackText = PDFDocument(url: firstPDF)?.string ?? ""
            expect(corruptStatus == .updated(2) && fallbackText.contains("This transcript is searchable.")
                       && !fallbackText.contains("Python notebook"),
                   "An unreadable reading edition falls back to the transcript without failing sync")

            expect(store.delete(id: newID), "Phone sync fixture deletes a transcript")
            let deleted = await waitForUpdate()
            expect(deleted == .updated(1) && !fm.fileExists(atPath: newPDF.path),
                   "Deleting a transcript removes its managed copy")
            expect(fm.fileExists(atPath: unrelated.path), "Phone sync preserves unrelated files")
            expect(LibraryPhoneSync(databaseURL: database).folder == folder, "Phone sync is configured after restart")

            sync.disable()
            record.title = "After disabling"
            expect(store.insert(record) != nil && sync.status == .off, "Saving after disabling leaves phone sync off")
            expect(LibraryPhoneSync(databaseURL: database).folder == nil, "Turning off phone sync persists")
        } catch {
            expect(false, "Phone sync fixture threw \(error.localizedDescription)")
        }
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

    private static func testPhoneTranscriptLinksAndCleanup() {
        let record = TranscriptRecord(
            title: "Transcript reading test", source: "", sourceType: "talk", summary: "Workshop notes",
            category: "Test", subcategory: "", keyIdeas: [],
            chapters: [Chapter(title: "Opening", start: "0:00", summary: "Start here."),
                       Chapter(title: "Final steps", start: "0:42", summary: "Find the later caption.")],
            todos: [], wordCount: 300
        )
        let raw = """
        0:00 Um, we start here. The, uhm, plan is simple.
        0:10 \(String(repeating: "The opening discussion covers the practical options. ", count: 35))
        0:40 We, uh, finish. It measures 4 um. I said “um”. Uh-huh, we agree. Then, um.
        0:50 In the example, uh oh was the response.
        """
        guard let data = try? LibraryReadingPDF.render(record, rawText: raw, highlights: ["We, uh, finish."]),
              let pdf = PDFDocument(data: data), let cover = pdf.page(at: 0) else {
            expect(false, "The chapter and cleanup PDF renders")
            return
        }
        let chapterLink = cover.annotations.first { annotation in
            cover.selection(for: annotation.bounds)?.string?.contains("Final steps") == true
        }
        let chapterPage = chapterLink?.destination?.page ?? (chapterLink?.action as? PDFActionGoTo)?.destination.page
        expect(chapterPage?.string?.contains("0:40") == true && chapterPage?.string?.contains("Final steps") == true,
               "A chapter between timestamps links to the corresponding earlier caption")

        let text = pdf.string?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        let transcript = text.components(separatedBy: "Full transcript").last ?? ""
        expect(transcript.contains("we start here. The plan is simple.") && transcript.contains("We finish.")
                   && transcript.contains("Then."), "Obvious fillers and their extra commas are removed")
        expect(transcript.contains("4 um") && transcript.contains("“um”") && transcript.contains("Uh-huh")
                   && transcript.contains("uh oh"), "Units, quoted words, and spoken responses stay readable")
        expect(text.contains("“We, uh, finish.”"), "Saved highlights retain their source wording")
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
    private static func testTodaySourcesAndCompletion() {
        withTempDirectory { dir in
            let file = dir.appendingPathComponent("todos.json")
            let reference = GoalStepReference(goalID: UUID(), stepID: UUID())
            let store = DailyTodos(file: file)
            var completed: [DailyTodos.Item] = []
            store.onCompleted = { completed.append($0) }
            expect(store.add("Read chapter 2", source: .library(id: 7, todo: "Read chapter 2")), "Library to-do added")
            expect(store.add("Read chapter 2 again", source: .library(id: 7, todo: "Read chapter 2")),
                   "Adding the same source reports success")
            store.add("Outline essay", source: .goalStep(reference))
            store.add("Follow up: Sync", source: .meeting(title: "Sync"))
            store.add("Plain item")
            expect(store.items.count == 4, "An open item with the same source isn't added twice")

            let reloaded = DailyTodos(file: file)
            expect(reloaded.items.map(\.source) == [.library(id: 7, todo: "Read chapter 2"), .goalStep(reference),
                                                     .meeting(title: "Sync"), nil],
                   "Every to-do source survives a reload")

            store.toggle(store.items[1].id)
            expect(completed.count == 1 && completed[0].source == .goalStep(reference),
                   "Checking off an item reports its source")
            store.toggle(store.items[1].id)
            expect(completed.count == 1, "Unchecking an item doesn't report completion")

            let legacy = dir.appendingPathComponent("legacy.json")
            try? Data(#"{"day":"2026-12-01","items":[{"title":"Old item"}]}"#.utf8).write(to: legacy)
            let legacyStore = DailyTodos(file: legacy)
            expect(legacyStore.storageError == nil && legacyStore.items.first?.source == nil,
                   "To-dos saved before sources existed still load")
        }
    }

    @MainActor
    private static func testMeetingAwareWalks() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        expect(FocusWalk.plan(at: now, nextMeetingStart: nil) == .full, "No meeting keeps the full walk")
        expect(FocusWalk.plan(at: now, nextMeetingStart: now.addingTimeInterval(40 * 60)) == .full,
               "A distant meeting keeps the full walk")
        expect(FocusWalk.plan(at: now, nextMeetingStart: now.addingTimeInterval(16.5 * 60)) == .shortened(14 * 60),
               "A meeting in 16.5 min shortens the walk to 14 min")
        expect(FocusWalk.plan(at: now, nextMeetingStart: now.addingTimeInterval(6 * 60)) == .tooClose(minutesUntil: 6),
               "A meeting in 6 min is too close for a walk")

        let walk = FocusWalk(start: now, duration: 14 * 60)
        expect(walk.end == now.addingTimeInterval(14 * 60) && walk.minutes == 14
                   && walk.remaining(at: now.addingTimeInterval(60)) == 13 * 60,
               "A shortened walk ends and counts down on its own length")
        expect(FocusWalk(start: now).duration == FocusWalk.standardDuration, "Walks default to 25 minutes")

        func event(_ id: String, _ start: Double, _ end: Double, allDay: Bool = false) -> CalendarSync.SyncedEvent {
            CalendarSync.SyncedEvent(id: id, eventIdentifier: id, calendarID: "fixture", title: id,
                                     startDate: now.addingTimeInterval(start * 60),
                                     endDate: now.addingTimeInterval(end * 60), isAllDay: allDay,
                                     calendarTitle: "Fixture", colorHex: 0, link: nil, isEditable: false)
        }
        let events = [event("All day", -600, 600, allDay: true), event("Standup", -10, 5),
                      event("Later", 60, 90), event("Review", 20, 50)]
        expect(CalendarSync.currentEvent(in: events, at: now)?.id == "Standup",
               "The in-progress timed event is found, ignoring all-day events")
        expect(CalendarSync.nextTimedEvent(in: events, after: now)?.id == "Review",
               "The soonest upcoming timed event is found")
        expect(CalendarSync.currentEvent(in: events, at: now.addingTimeInterval(10 * 60)) == nil,
               "No event is in progress between meetings")
    }

    @MainActor
    private static func testGoalTimeWindows() {
        withTempDirectory { dir in
            let book = GoalBook(file: dir.appendingPathComponent("goals.json"))
            guard let goalID = book.addGoal("Morning run") else {
                expect(false, "Goal fixture saved")
                return
            }
            let step = GoalStep(title: "Run 2 miles")
            _ = book.addSteps([step], to: goalID)
            book.updateGoalSchedule(goalID, timeWindow: .morning)
            let reference = GoalStepReference(goalID: goalID, stepID: step.id)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
            let nine = calendar.date(byAdding: .hour, value: 9, to: day)!
            let eight = calendar.date(byAdding: .hour, value: 20, to: day)!
            expect(book.isInTimeWindow(reference, at: nine), "A morning goal can be suggested at 9 am")
            expect(!book.isInTimeWindow(reference, at: eight), "A morning goal isn't suggested at 8 pm")
            let unknown = GoalStepReference(goalID: UUID(), stepID: UUID())
            expect(book.isInTimeWindow(unknown, at: eight), "An unknown goal doesn't block suggestions")
        }
    }

    @MainActor
    private static func testDogRoamingTargets() {
        let bounds = DogRoamer.Bounds(homeX: 1000, minX: 10, maxX: 1200, dogWidth: 210)
        let strolls = stride(from: 0.0, through: 1.0, by: 0.05).map {
            DogRoamer.target(for: .stroll, bounds: bounds, random: $0)
        }
        expect(strolls.allSatisfy { $0 >= bounds.minX && $0 <= bounds.maxX }, "Strolls stay on screen")
        expect(strolls.allSatisfy { abs($0 - bounds.homeX) <= DogRoamer.strollRadius }, "Strolls stay near home")
        expect(strolls.allSatisfy { abs($0 - bounds.homeX) >= 80 || $0 == bounds.maxX }, "A stroll goes somewhere")
        expect(DogRoamer.target(for: .stroll, bounds: bounds, random: 0.99) == bounds.maxX,
               "A stroll toward the edge stops at the screen edge")
        expect(DogRoamer.target(for: .walkPace, bounds: bounds, random: 0, leg: 0) == 840
                   && DogRoamer.target(for: .walkPace, bounds: bounds, random: 0, leg: 1) == 1160,
               "Walk pacing alternates around home")
        expect(DogRoamer.target(for: .greet(mouseX: 905), bounds: bounds, random: 0) == 800,
               "A greeting heads under the pointer")
        expect(DogRoamer.target(for: .greet(mouseX: 0), bounds: bounds, random: 0) == 600,
               "A greeting stays within reach of home")
        expect(DogRoamer.target(for: .fetch(targetX: 5000), bounds: bounds, random: 0) == bounds.maxX,
               "Fetching never leaves the screen")
    }

    private static func testFetchThrows() {
        let left = FetchThrow.fromDog(x: 1300, height: 60, minX: 0, maxX: 1440, random: 0.5)
        expect(left.direction == -1, "The dog throws toward the roomier side")
        expect(left.distance == 300, "A mid-strength throw goes 300 points")
        expect(left.position(at: 0).x == 1300 && left.position(at: 0).height == 60, "The ball leaves the dog's mouth")
        expect(left.position(at: FetchThrow.flightTime / 2).height > 60, "The ball arcs upward")
        let rest = left.position(at: left.duration + 1)
        expect(rest.height == 0 && abs(rest.x - left.restX) < 0.001, "The ball comes to rest where expected")
        expect(abs(left.position(at: FetchThrow.flightTime).x - left.landingX) < 0.001, "The arc ends at the landing spot")

        let cramped = FetchThrow.fromDog(x: 300, height: 0, minX: 0, maxX: 500, random: 1)
        expect(cramped.direction == -1 && cramped.restX >= 24 - 0.001, "A throw is shortened to stay on screen")

        let flick = FetchThrow.fromRelease(x: 700, height: 30, velocityX: 900, minX: 0, maxX: 1440)
        expect(flick.direction == 1 && flick.distance == 360, "A flick throws the way it was moving, scaled by speed")
        let lob = FetchThrow.fromRelease(x: 700, height: 30, velocityX: 5, minX: 0, maxX: 1440)
        expect(lob.distance == 120, "A gentle release still tosses the ball a short way")
    }

    @MainActor
    private static func testContextSignals() {
        expect(MusicState.isPlaying(["Player State": "Playing"]) == true, "A playing track is detected")
        expect(MusicState.isPlaying(["Player State": "Paused"]) == false, "A paused track isn't playing")
        expect(MusicState.isPlaying(["Name": "Song"]) == nil && MusicState.isPlaying(nil) == nil,
               "A notification without a player state is ignored")

        expect(BatteryState.isLow(percent: 15, charging: false), "15% on battery is low")
        expect(!BatteryState.isLow(percent: 16, charging: false), "16% on battery isn't low")
        expect(!BatteryState.isLow(percent: 5, charging: true), "A charging battery isn't low")

        expect(ContextSignals.isOnCall(cameraOn: true, microphoneOn: false, frontmostBundleID: nil, inMeeting: false),
               "An active camera means a call")
        expect(ContextSignals.isOnCall(cameraOn: false, microphoneOn: true, frontmostBundleID: "us.zoom.xos", inMeeting: false),
               "The microphone in Zoom means a call")
        expect(ContextSignals.isOnCall(cameraOn: false, microphoneOn: true, frontmostBundleID: "com.apple.Safari", inMeeting: true),
               "The microphone during a calendar meeting means a call")
        expect(!ContextSignals.isOnCall(cameraOn: false, microphoneOn: true, frontmostBundleID: "com.apple.Safari", inMeeting: false),
               "The microphone alone in another app isn't a call")

        // Reading the real hardware must not crash, with or without a battery or camera.
        let signals = ContextSignals()
        signals.poll(frontmostBundleID: nil, inMeeting: false)
        _ = BatteryState.current()
        expect(true, "Hardware signals can be read")
    }

    private static func testSeasonalOutfitsAndSounds() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func day(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
        }
        expect(SeasonalOutfit.current(on: day(12, 1), calendar: calendar) == .santaHat, "Santa hat in December")
        expect(SeasonalOutfit.current(on: day(1, 1), calendar: calendar) == .partyHat, "Party hat on New Year's Day")
        expect(SeasonalOutfit.current(on: day(1, 2), calendar: calendar) == nil, "No hat on January 2")
        expect(SeasonalOutfit.current(on: day(10, 30), calendar: calendar) == .witchHat, "Witch hat before Halloween")
        expect(SeasonalOutfit.current(on: day(10, 24), calendar: calendar) == nil, "No witch hat in mid-October")
        expect(SeasonalOutfit.current(on: day(6, 1), calendar: calendar) == nil, "No hat in June")
        expect(SeasonalOutfit.current(on: day(2, 14), calendar: calendar) == .heartBoppers, "Heart boppers on Valentine's Day")
        expect(SeasonalOutfit.current(on: day(3, 17), calendar: calendar) == .shamrockHat, "Shamrock hat on St. Patrick's Day")
        expect(SeasonalOutfit.current(on: day(3, 18), calendar: calendar) == nil, "No hat the day after St. Patrick's Day")

        func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        }
        let met = date(2025, 6, 1)
        expect(SeasonalOutfit.yearsTogether(on: date(2025, 6, 1), metOn: met, calendar: calendar) == nil,
               "The day you meet isn't an anniversary")
        expect(SeasonalOutfit.yearsTogether(on: date(2026, 6, 1), metOn: met, calendar: calendar) == 1, "One year together")
        expect(SeasonalOutfit.yearsTogether(on: date(2028, 6, 1), metOn: met, calendar: calendar) == 3, "Three years together")
        expect(SeasonalOutfit.yearsTogether(on: date(2026, 6, 2), metOn: met, calendar: calendar) == nil, "No anniversary the next day")
        expect(SeasonalOutfit.current(on: date(2026, 6, 1), metOn: met, calendar: calendar) == .birthdayHat,
               "Birthday hat on the anniversary")
        expect(SeasonalOutfit.current(on: date(2026, 12, 10), metOn: date(2025, 12, 10), calendar: calendar) == .birthdayHat,
               "The anniversary wins over a holiday hat")
        let leap = date(2024, 2, 29)
        expect(SeasonalOutfit.yearsTogether(on: date(2025, 2, 28), metOn: leap, calendar: calendar) == 1,
               "A leap-day meeting is celebrated on February 28")
        expect(SeasonalOutfit.yearsTogether(on: date(2028, 2, 29), metOn: leap, calendar: calendar) == 4
               && SeasonalOutfit.yearsTogether(on: date(2028, 2, 28), metOn: leap, calendar: calendar) == nil,
               "A leap-day meeting is celebrated on February 29 in leap years")
        expect(AppState.anniversaryText(years: 1).hasPrefix("One year together")
               && AppState.anniversaryText(years: 2).hasPrefix("2 years together"), "Anniversary copy counts the years")
        expect(ActivityTracker.dayDate("2025-06-01").map { calendar.component(.day, from: $0) } == 1
               && ActivityTracker.dayDate("2025-13-01") == nil && ActivityTracker.dayDate("notes") == nil,
               "Day keys parse only when they're real dates")

        for reminder in CoachReminder.allCases {
            let message = AppState.coachMessage(for: reminder)
            expect(message.text.count <= 40 && !message.text.contains(where: \.isNumber),
                   "Coach reminders are one short sentence with numbers kept in the context line")
        }

        for sound in DogSounds.Sound.allCases {
            let samples = DogSounds.samples(for: sound, sampleRate: 8_000)
            let peak = samples.map { abs($0) }.max() ?? 0
            expect(samples.count == Int(sound.duration * 8_000) && peak > 0.2 && peak <= 1,
                   "Each dog sound is audible without clipping")
            expect(abs(samples.first ?? 1) < 0.05 && abs(samples.last ?? 1) < 0.05, "Each dog sound fades in and out")
        }
    }

    private static func testDogTricks() {
        expect(DogTrick.unlocked(bestStreak: 0) == [.shake, .spin, .playBow, .beg], "Four tricks are known from the start")
        expect(DogTrick.unlocked(bestStreak: 3).contains(.dance) && !DogTrick.unlocked(bestStreak: 3).contains(.rollOver),
               "Dance is learned at a 3-day streak")
        expect(DogTrick.unlocked(bestStreak: 5).contains(.rollOver) && !DogTrick.unlocked(bestStreak: 9).contains(.playDead),
               "Roll over is learned at 5 days; play dead needs 10")
        expect(DogTrick.unlocked(bestStreak: 10).count == DogTrick.allCases.count, "Every trick is known by 10 days")
        expect(DogTrick.learned(from: 2, to: 5) == [.dance, .rollOver], "Crossing two thresholds learns both tricks")
        expect(DogTrick.learned(from: 5, to: 6).isEmpty, "No trick is learned between thresholds")
        expect(DogTrick.allCases.filter(\.isSoloPlay).allSatisfy { $0.requiredStreak <= 3 },
               "Solo play only uses early tricks")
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
            expect(store.add("Standup", on: day), "CalendarEvents saves a local event")
            expect(store.events(on: day).count == 1, "CalendarEvents.events(on:) returns added event")

            let reopened = CalendarEvents(file: file)
            expect(reopened.events(on: day).map(\.title) == ["Standup"], "Local calendar events reload from disk")
            if let event = reopened.events(on: day).first {
                expect(reopened.remove(event.id) && reopened.events(on: day).isEmpty,
                       "CalendarEvents removes an event from the agenda")
            }

            let blockedParent = dir.appendingPathComponent("file-instead-of-directory")
            try? Data("fixture".utf8).write(to: blockedParent)
            let blocked = CalendarEvents(file: blockedParent.appendingPathComponent("events.json"))
            expect(!blocked.add("Should stay a draft", on: day) && blocked.events(on: day).isEmpty,
                   "A failed local save leaves the agenda unchanged")
            expect(blocked.storageError != nil, "A failed local save reports an error")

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
    private static func testCalendarMonthAndEventCoverage() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        func date(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
        }

        let month = CalendarMonth(containing: date(2, 28), calendar: calendar)
        expect(month?.days.count == 35 && month?.days.first == date(1, 26) && month?.days.last == date(3, 1),
               "Calendar month includes adjacent dates and follows the first weekday")
        let windows = CalendarSync.queryWindows(viewing: date(2, 28), now: date(3, 28), calendar: calendar)
        expect(windows.contains { $0.start <= date(2, 1) && $0.end > date(2, 28) },
               "The February grid loads in full when viewed 28 days later")
        expect(windows.contains { $0.start <= date(3, 28) && $0.end > date(3, 29) },
               "Today and tomorrow remain loaded while browsing another month")

        func event(_ id: String, from start: Date, to end: Date) -> CalendarSync.SyncedEvent {
            CalendarSync.SyncedEvent(id: id, eventIdentifier: id, calendarID: "fixture", title: id,
                                     startDate: start, endDate: end, isAllDay: true, calendarTitle: "Fixture",
                                     colorHex: 0, link: nil, isEditable: false)
        }
        let longEvent = event("Long event", from: date(1, 1), to: date(3, 30))
        let allDay = event("All day", from: date(2, 1), to: date(2, 2))
        let overnight = event("Overnight", from: date(2, 1, hour: 23), to: date(2, 2, hour: 1))
        let index = CalendarSync.index([longEvent, allDay, overnight], in: windows, calendar: calendar)
        expect(index[date(3, 28)]?.map(\.id) == [longEvent.id],
               "Long events appear on visible days over 62 days after they started")
        expect(index[date(2, 1)]?.map(\.id) == [longEvent.id, allDay.id, overnight.id],
               "The agenda includes all events overlapping the selected day")
        expect(index[date(2, 2)]?.map(\.id) == [longEvent.id, overnight.id],
               "Events ending at midnight stay off the next day's agenda")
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

        // Bubble copy stays short and leaves the counts to the context line.
        let busy = DistractionThresholdEvent(trigger: .minutes, host: "reddit.com", totalVisits: 7, totalSeconds: 1500, date: now)
        let longStep = GoalStep(title: String(repeating: "Practice conversational phrases ", count: 6), estimatedMinutes: 10)
        let study = TranscriptRecord(title: "Transformers explained", source: "", sourceType: "talk", summary: "",
                                     category: "AI", subcategory: "", keyIdeas: [String(repeating: "Attention is all ", count: 12)],
                                     chapters: [], todos: [], wordCount: 10)
        for plans in [[], [GoalPlan(title: "Spanish", steps: [longStep])]] {
            for transcripts in [[], [study]] {
                let suggestion = DistractionRedirectEngine.localSuggestion(event: busy, plans: plans, pinnedStep: nil,
                                                                           transcripts: transcripts, recentKeys: [])
                expect(suggestion.message.count <= 120, "Redirect messages fit in 120 characters")
                expect(!suggestion.message.contains("7") && !suggestion.message.contains("25"),
                       "Redirect messages don't repeat the visit or minute counts")
            }
        }
        expect(!busy.summaryBadge.contains("wasted"), "The context line isn't judgmental")
        expect(DistractionRedirectEngine.clamped("short") == "short", "Short messages aren't clamped")
        let clamp = DistractionRedirectEngine.clamped(String(repeating: "word ", count: 40))
        expect(clamp.count <= 120 && clamp.hasSuffix("…") && !clamp.contains("wor…"), "Long messages are cut at a word")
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
