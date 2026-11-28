import AppKit
import Combine
import EventKit
import Foundation

/// Native macOS Calendar bridge (reads & writes iCloud, Google, Exchange calendars signed into macOS).
@MainActor
final class CalendarSync: ObservableObject {
    enum Status: Equatable {
        case notDetermined
        case authorized
        case denied
    }

    struct SyncedEvent: Identifiable, Equatable {
        let id: String
        let eventIdentifier: String
        let title: String
        let startDate: Date
        let endDate: Date
        let isAllDay: Bool
        let calendarTitle: String
        let colorHex: UInt32
        let meetingURL: URL?
        let isEditable: Bool

        var timeLabel: String {
            if isAllDay { return "All day" }
            return startDate.formatted(date: .omitted, time: .shortened)
        }

        var durationMinutes: Int {
            max(0, Int(endDate.timeIntervalSince(startDate) / 60))
        }
    }

    struct DayShape {
        let eventCount: Int
        let bestBlockStart: Date?
        let bestBlockEnd: Date?

        var bestBlockMinutes: Int {
            guard let start = bestBlockStart, let end = bestBlockEnd else { return 0 }
            return max(0, Int(end.timeIntervalSince(start) / 60))
        }
    }

    @Published private(set) var status: Status = .notDetermined
    @Published private(set) var events: [SyncedEvent] = []
    @Published private(set) var lastError: String?

    private let store = EKEventStore()
    private var loadedMonth = Date()
    private var eventsByDay: [String: [SyncedEvent]] = [:]
    private var storeObserver: AnyCancellable?

    var isAuthorized: Bool { status == .authorized }

    init() {
        refreshAuthorizationStatus()
        storeObserver = NotificationCenter.default.publisher(for: .EKEventStoreChanged)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reload()
            }
        if isAuthorized {
            reload()
        }
    }

    func refreshAuthorizationStatus() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized:
            status = .authorized
        case .notDetermined:
            status = .notDetermined
        case .denied, .restricted, .writeOnly:
            status = .denied
        @unknown default:
            status = .denied
        }
    }

    func requestAccess() {
        lastError = nil
        Task {
            do {
                let granted = try await store.requestFullAccessToEvents()
                await MainActor.run {
                    self.refreshAuthorizationStatus()
                    if granted || self.isAuthorized {
                        self.reload()
                    }
                }
            } catch {
                await MainActor.run {
                    self.refreshAuthorizationStatus()
                    self.lastError = "Couldn’t connect to Calendar."
                }
            }
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func loadMonth(_ month: Date) {
        loadedMonth = month
        guard isAuthorized else { return }
        reload()
    }

    func reload() {
        guard isAuthorized else {
            events = []
            eventsByDay = [:]
            return
        }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let monthStart = calendar.startOfDay(for: loadedMonth)

        // Fetch bounded windows around today and the viewed month instead of spanning years between them.
        var windows: [(Date, Date)] = []
        if let start = calendar.date(byAdding: .month, value: -1, to: todayStart),
           let end = calendar.date(byAdding: .month, value: 2, to: todayStart) {
            windows.append((start, end))
        }
        let monthGap = abs(calendar.dateComponents([.day], from: todayStart, to: monthStart).day ?? 0)
        if monthGap > 28,
           let start = calendar.date(byAdding: .month, value: -1, to: monthStart),
           let end = calendar.date(byAdding: .month, value: 2, to: monthStart) {
            windows.append((start, end))
        }

        var seen: Set<String> = []
        var mapped: [SyncedEvent] = []
        for (start, end) in windows {
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            for event in store.events(matching: predicate) where event.status != .canceled {
                let id = "\(event.eventIdentifier ?? UUID().uuidString)-\(Int(event.startDate.timeIntervalSince1970))"
                guard seen.insert(id).inserted else { continue }
                mapped.append(SyncedEvent(
                    id: id,
                    eventIdentifier: event.eventIdentifier ?? "",
                    title: (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled event" : event.title,
                    startDate: event.startDate,
                    endDate: event.endDate,
                    isAllDay: event.isAllDay,
                    calendarTitle: event.calendar?.title ?? "Calendar",
                    colorHex: Self.hexColor(from: event.calendar?.cgColor),
                    meetingURL: Self.extractMeetingURL(from: event),
                    isEditable: event.calendar?.allowsContentModifications ?? false
                ))
            }
        }
        mapped.sort { a, b in
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            return a.startDate < b.startDate
        }
        events = mapped
        rebuildIndex(mapped, calendar: calendar)
    }

    private func rebuildIndex(_ items: [SyncedEvent], calendar: Calendar) {
        var index: [String: [SyncedEvent]] = [:]
        for event in items {
            let firstDay = calendar.startOfDay(for: event.startDate)
            let lastInstant = event.endDate > event.startDate
                ? event.endDate.addingTimeInterval(-1)
                : event.startDate
            let lastDay = calendar.startOfDay(for: lastInstant)
            var cursor = firstDay
            var count = 0
            while cursor <= lastDay && count < 62 {
                index[ActivityTracker.dayString(cursor), default: []].append(event)
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
                count += 1
            }
        }
        eventsByDay = index
    }

    func events(on day: Date) -> [SyncedEvent] {
        eventsByDay[ActivityTracker.dayString(day)] ?? []
    }

    func hasEvent(on day: Date) -> Bool {
        !events(on: day).isEmpty
    }

    func dotColorHex(on day: Date) -> UInt32? {
        events(on: day).first?.colorHex
    }

    /// Saves an event into the user's default macOS calendar (syncs to Google/iCloud).
    /// Supports optional natural time like "3pm Dentist", "10:30am Coffee", or "14:00 Review".
    @discardableResult
    func addEvent(_ raw: String, on day: Date) -> Bool {
        guard isAuthorized,
              let targetCalendar = store.defaultCalendarForNewEvents,
              targetCalendar.allowsContentModifications else { return false }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let parsed = Self.parseTitleAndTime(trimmed, on: day)
        let event = EKEvent(eventStore: store)
        event.calendar = targetCalendar
        event.title = parsed.title
        if let start = parsed.start {
            event.isAllDay = false
            event.startDate = start
            event.endDate = start.addingTimeInterval(60 * 60)
        } else {
            let dayStart = Calendar.current.startOfDay(for: day)
            event.isAllDay = true
            event.startDate = dayStart
            event.endDate = dayStart
        }

        do {
            try store.save(event, span: .thisEvent, commit: true)
            reload()
            return true
        } catch {
            lastError = "Couldn’t save to Calendar."
            return false
        }
    }

    @discardableResult
    func removeEvent(_ synced: SyncedEvent) -> Bool {
        guard isAuthorized, synced.isEditable, !synced.eventIdentifier.isEmpty else { return false }
        let windowStart = synced.startDate.addingTimeInterval(-60)
        let windowEnd = max(synced.endDate, synced.startDate).addingTimeInterval(60)
        let predicate = store.predicateForEvents(withStart: windowStart, end: windowEnd, calendars: nil)
        let occurrence = store.events(matching: predicate).first { candidate in
            candidate.eventIdentifier == synced.eventIdentifier
                && abs(candidate.startDate.timeIntervalSince(synced.startDate)) < 1
        }
        let target: EKEvent?
        if let occurrence {
            target = occurrence
        } else if let direct = store.event(withIdentifier: synced.eventIdentifier),
                  abs(direct.startDate.timeIntervalSince(synced.startDate)) < 1 {
            target = direct
        } else {
            target = nil
        }
        guard let event = target else { return false }
        do {
            try store.remove(event, span: .thisEvent, commit: true)
            reload()
            return true
        } catch {
            lastError = "Couldn’t remove from Calendar."
            return false
        }
    }

    // MARK: - Proactive assistant queries

    /// Timed event starting in 1...8 minutes.
    func upcomingRunwayEvent(at now: Date) -> SyncedEvent? {
        guard isAuthorized else { return nil }
        return events(on: now).first { event in
            guard !event.isAllDay else { return false }
            let until = event.startDate.timeIntervalSince(now)
            return until >= 60 && until <= 8 * 60
        }
    }

    /// Timed event (>= 15 min) that finished 1...5 minutes ago.
    func recentlyEndedEvent(at now: Date) -> SyncedEvent? {
        guard isAuthorized else { return nil }
        return events(on: now).last { event in
            guard !event.isAllDay, event.durationMinutes >= 15 else { return false }
            let sinceEnd = now.timeIntervalSince(event.endDate)
            return sinceEnd >= 60 && sinceEnd <= 5 * 60
        }
    }

    /// Summarizes today's timed events and finds the longest open focus block before 6 PM.
    func dayShape(at now: Date) -> DayShape? {
        guard isAuthorized else { return nil }
        let calendar = Calendar.current
        let todayTimed = events(on: now).filter { !$0.isAllDay }
        guard !todayTimed.isEmpty else { return nil }

        let dayStart = calendar.startOfDay(for: now)
        let workStart = max(now, calendar.date(byAdding: .hour, value: 9, to: dayStart) ?? now)
        let workEnd = calendar.date(byAdding: .hour, value: 18, to: dayStart) ?? workStart

        var bestStart: Date?
        var bestEnd: Date?
        var cursor = workStart

        if workStart < workEnd {
            let busy = todayTimed
                .map { (max($0.startDate, workStart), min($0.endDate, workEnd)) }
                .filter { $0.0 < $0.1 }
                .sorted { $0.0 < $1.0 }

            for (s, e) in busy {
                if s > cursor {
                    let gap = s.timeIntervalSince(cursor)
                    let best = (bestEnd?.timeIntervalSince(bestStart ?? cursor) ?? 0)
                    if gap > best { bestStart = cursor; bestEnd = s }
                }
                if e > cursor { cursor = e }
            }
            if workEnd > cursor {
                let gap = workEnd.timeIntervalSince(cursor)
                let best = (bestEnd?.timeIntervalSince(bestStart ?? cursor) ?? 0)
                if gap > best { bestStart = cursor; bestEnd = workEnd }
            }
        }

        return DayShape(eventCount: todayTimed.count, bestBlockStart: bestStart, bestBlockEnd: bestEnd)
    }

    // MARK: - Helpers

    private static func hexColor(from cgColor: CGColor?) -> UInt32 {
        guard let color = cgColor.flatMap({ NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }) else {
            return 0x3C776B
        }
        let r = UInt32(max(0, min(255, (color.redComponent * 255).rounded())))
        let g = UInt32(max(0, min(255, (color.greenComponent * 255).rounded())))
        let b = UInt32(max(0, min(255, (color.blueComponent * 255).rounded())))
        return (r << 16) | (g << 8) | b
    }

    private static let meetingHosts = [
        "zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com",
        "webex.com", "whereby.com", "facetime.apple.com", "cal.com", "around.co", "app.slack.com"
    ]

    private static func isSafeWebURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
              components.user == nil, components.password == nil,
              let host = components.host, !host.isEmpty else { return false }
        return true
    }

    private static func matchesMeetingHost(_ host: String) -> Bool {
        meetingHosts.contains { domain in
            host == domain || host.hasSuffix("." + domain)
        }
    }

    private static func extractMeetingURL(from event: EKEvent) -> URL? {
        var candidates: [URL] = []
        let safeEventURL: URL? = event.url.flatMap { isSafeWebURL($0) ? $0 : nil }
        if let safeEventURL {
            candidates.append(safeEventURL)
        }
        let text = [event.location, event.notes].compactMap { $0 }.joined(separator: "\n")
        if !text.isEmpty, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in detector.matches(in: text, range: range) {
                if let url = match.url, isSafeWebURL(url) {
                    candidates.append(url)
                }
            }
        }
        if let video = candidates.first(where: { url in
            guard let host = url.host?.lowercased() else { return false }
            return matchesMeetingHost(host)
        }) {
            return video
        }
        return safeEventURL
    }

    /// Parses optional leading time like "3pm Dentist", "10:30 am Standup", or "14:00 Review".
    static func parseTitleAndTime(_ input: String, on day: Date) -> (title: String, start: Date?) {
        let pattern = #"^(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\b[\s\-–:]*(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return (input, nil)
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard let match = regex.firstMatch(in: input, range: range),
              let hourRange = Range(match.range(at: 1), in: input),
              let titleRange = Range(match.range(at: 4), in: input),
              var hour = Int(input[hourRange]) else {
            return (input, nil)
        }

        let minute: Int
        if let minRange = Range(match.range(at: 2), in: input), let m = Int(input[minRange]) {
            minute = m
        } else {
            minute = 0
        }

        let meridiem = Range(match.range(at: 3), in: input).map { input[$0].lowercased() }
        // Require either am/pm or an explicit colon (e.g. "14:00") so "3 apples" isn't parsed as 3:00.
        guard meridiem != nil || match.range(at: 2).location != NSNotFound else {
            return (input, nil)
        }

        if let meridiem {
            guard hour >= 1 && hour <= 12 else { return (input, nil) }
            if meridiem == "pm" && hour < 12 { hour += 12 }
            if meridiem == "am" && hour == 12 { hour = 0 }
        } else {
            guard hour >= 0 && hour <= 23 else { return (input, nil) }
        }
        guard minute >= 0 && minute <= 59 else { return (input, nil) }

        let title = input[titleRange].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return (input, nil) }

        var comps = Calendar.current.dateComponents([.year, .month, .day], from: day)
        comps.hour = hour
        comps.minute = minute
        return (title, Calendar.current.date(from: comps))
    }
}
