import Foundation
import Combine

/// Events saved against a calendar day, stored beside the other Doggo data.
@MainActor
final class CalendarEvents: ObservableObject {
    struct Event: Codable, Identifiable, Equatable {
        var id = UUID()
        var day: String
        var title: String
    }

    private struct Saved: Codable {
        var events: [Event]
    }

    static let limitPerDay = 8

    @Published private(set) var events: [Event] = [] {
        didSet { eventsByDay = Dictionary(grouping: events, by: \.day) }
    }
    @Published private(set) var storageError: String?
    @Published var selected = Calendar.current.startOfDay(for: Date())

    private let file: URL
    private var canWrite = true
    private var eventsByDay: [String: [Event]] = [:]
    private var lastTodayKey = ActivityTracker.dayString(Date())

    init(file: URL = Prefs.supportDirectory.appendingPathComponent("calendar-events.json")) {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
            events = saved.events
            eventsByDay = Dictionary(grouping: saved.events, by: \.day)
        } catch {
            canWrite = false
            storageError = "Doggo couldn’t read your saved calendar events."
        }
    }

    func rollDayIfNeeded(now: Date = Date()) {
        let todayKey = ActivityTracker.dayString(now)
        guard todayKey != lastTodayKey else { return }
        if ActivityTracker.dayString(selected) == lastTodayKey {
            selected = Calendar.current.startOfDay(for: now)
        }
        lastTodayKey = todayKey
    }

    func events(on day: Date) -> [Event] {
        eventsByDay[ActivityTracker.dayString(day)] ?? []
    }

    func hasEvent(on day: Date) -> Bool {
        !(eventsByDay[ActivityTracker.dayString(day)]?.isEmpty ?? true)
    }

    func add(_ title: String, on day: Date) {
        guard canWrite else { return }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, events(on: day).count < Self.limitPerDay else { return }
        events.append(Event(day: ActivityTracker.dayString(day), title: title))
        save()
    }

    func remove(_ id: UUID) {
        guard canWrite, events.contains(where: { $0.id == id }) else { return }
        events.removeAll { $0.id == id }
        save()
    }

    private func save() {
        guard canWrite else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Saved(events: events)).write(to: file, options: .atomic)
            storageError = nil
        } catch {
            storageError = "Couldn’t save calendar events. Will retry on next change."
        }
    }
}
