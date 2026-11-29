import Foundation
import Combine

/// The full weeks shown in the dock, including the neighboring dates.
struct CalendarMonth {
    let interval: DateInterval
    let days: [Date]
    let visibleInterval: DateInterval

    init?(containing date: Date, calendar: Calendar) {
        guard let interval = calendar.dateInterval(of: .month, for: date),
              let dayRange = calendar.range(of: .day, in: .month, for: date) else { return nil }
        let lead = (calendar.component(.weekday, from: interval.start) - calendar.firstWeekday + 7) % 7
        let cellCount = ((lead + dayRange.count + 6) / 7) * 7
        guard let first = calendar.date(byAdding: .day, value: -lead, to: interval.start),
              let end = calendar.date(byAdding: .day, value: cellCount, to: first) else { return nil }
        self.interval = interval
        days = (0..<cellCount).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: first).map { calendar.startOfDay(for: $0) }
        }
        visibleInterval = DateInterval(start: calendar.startOfDay(for: first), end: calendar.startOfDay(for: end))
    }
}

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

    func clearError() {
        if canWrite, storageError != nil { storageError = nil }
    }

    @discardableResult
    func add(_ title: String, on day: Date) -> Bool {
        guard canWrite else { return false }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        guard events(on: day).count < Self.limitPerDay else {
            storageError = "This day already has \(Self.limitPerDay) local events."
            return false
        }
        return save(events + [Event(day: ActivityTracker.dayString(day), title: title)])
    }

    @discardableResult
    func remove(_ id: UUID) -> Bool {
        guard canWrite, events.contains(where: { $0.id == id }) else { return false }
        return save(events.filter { $0.id != id })
    }

    private func save(_ updated: [Event]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Saved(events: updated)).write(to: file, options: .atomic)
            events = updated
            storageError = nil
            return true
        } catch {
            storageError = "Couldn’t save local events. Try again."
            return false
        }
    }
}
