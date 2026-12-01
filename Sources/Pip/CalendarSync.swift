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

    struct Destination: Identifiable, Equatable {
        let id: String
        let title: String
        let account: String
        let isDefault: Bool

        var label: String { account.isEmpty ? title : "\(title) · \(account)" }
    }

    struct EventLink: Equatable {
        let url: URL
        let isMeeting: Bool

        var label: String { isMeeting ? "Join meeting" : "Open event link" }
    }

    struct SyncedEvent: Identifiable, Equatable {
        let id: String
        let eventIdentifier: String
        let calendarID: String
        let title: String
        let startDate: Date
        let endDate: Date
        let isAllDay: Bool
        let calendarTitle: String
        let colorHex: UInt32
        let link: EventLink?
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
    @Published private(set) var destinations: [Destination] = []
    @Published private(set) var requestingAccess = false
    @Published private(set) var lastError: String?

    private let store = EKEventStore()
    private var loadedMonth = Date()
    private var eventsByDay: [Date: [SyncedEvent]] = [:]
    private var storeObserver: AnyCancellable?

    var isAuthorized: Bool { status == .authorized }

    init() {
        let notifications = NotificationCenter.default
        storeObserver = notifications.publisher(for: .EKEventStoreChanged, object: store)
            .merge(with: notifications.publisher(for: NSApplication.didBecomeActiveNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reload()
            }
        reload()
    }

    private func refreshAuthorizationStatus() {
        let updated: Status
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized:
            updated = .authorized
        case .notDetermined:
            updated = .notDetermined
        case .denied, .restricted, .writeOnly:
            updated = .denied
        @unknown default:
            updated = .denied
        }
        if status != updated { status = updated }
        if updated != .authorized {
            eventsByDay = [:]
            if !events.isEmpty { events = [] }
            if !destinations.isEmpty { destinations = [] }
        }
    }

    func requestAccess() {
        guard !requestingAccess else { return }
        lastError = nil
        requestingAccess = true
        Task {
            defer { requestingAccess = false }
            do {
                _ = try await store.requestFullAccessToEvents()
                reload()
            } catch {
                refreshAuthorizationStatus()
                lastError = "Couldn’t connect to Calendar."
            }
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func clearError() {
        if lastError != nil { lastError = nil }
    }

    func loadMonth(_ month: Date) {
        loadedMonth = month
        reload()
    }

    func reload() {
        refreshAuthorizationStatus()
        guard isAuthorized else { return }
        reloadDestinations()
        let calendar = Calendar.current
        let windows = Self.queryWindows(viewing: loadedMonth, now: Date(), calendar: calendar)

        var seen: Set<String> = []
        var mapped: [SyncedEvent] = []
        for window in windows {
            let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: nil)
            for event in store.events(matching: predicate) where event.status != .canceled {
                guard let start = event.startDate, let end = event.endDate else { continue }
                let calendarID = event.calendar?.calendarIdentifier ?? ""
                let eventID = event.eventIdentifier ?? ""
                let id = "\(calendarID)/\(event.eventIdentifier ?? event.calendarItemIdentifier)/\(start.timeIntervalSinceReferenceDate)"
                guard seen.insert(id).inserted else { continue }
                let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                mapped.append(SyncedEvent(
                    id: id,
                    eventIdentifier: eventID,
                    calendarID: calendarID,
                    title: title.isEmpty ? "Untitled event" : title,
                    startDate: start,
                    endDate: end,
                    isAllDay: event.isAllDay,
                    calendarTitle: event.calendar?.title ?? "Calendar",
                    colorHex: Self.hexColor(from: event.calendar?.cgColor),
                    link: Self.extractLink(from: event),
                    isEditable: !eventID.isEmpty && (event.calendar?.allowsContentModifications ?? false)
                ))
            }
        }
        mapped.sort { a, b in
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            if a.startDate != b.startDate { return a.startDate < b.startDate }
            return a.id < b.id
        }
        eventsByDay = Self.index(mapped, in: windows, calendar: calendar)
        events = mapped
    }

    private func reloadDestinations() {
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        let updated = store.calendars(for: .event)
            .filter(\.allowsContentModifications)
            .map {
                Destination(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "",
                            isDefault: $0.calendarIdentifier == defaultID)
            }
            .sorted { a, b in
                if a.isDefault != b.isDefault { return a.isDefault }
                let order = a.label.localizedStandardCompare(b.label)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            }
        if updated != destinations { destinations = updated }
    }

    static func queryWindows(viewing month: Date, now: Date, calendar: Calendar) -> [DateInterval] {
        let visible = CalendarMonth(containing: month, calendar: calendar)?.visibleInterval
        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let afterTomorrow = calendar.date(byAdding: .day, value: 2, to: today) else {
            return visible.map { [$0] } ?? []
        }
        let nearby = DateInterval(start: calendar.startOfDay(for: yesterday), end: calendar.startOfDay(for: afterTomorrow))
        guard let visible else { return [nearby] }
        if nearby.intersects(visible) {
            return [DateInterval(start: min(nearby.start, visible.start), end: max(nearby.end, visible.end))]
        }
        return [nearby, visible]
    }

    static func index(_ items: [SyncedEvent], in windows: [DateInterval], calendar: Calendar) -> [Date: [SyncedEvent]] {
        var index: [Date: [SyncedEvent]] = [:]
        for event in items {
            let firstDay = calendar.startOfDay(for: event.startDate)
            for window in windows {
                var day = max(firstDay, window.start)
                while day < window.end && (day == firstDay || day < event.endDate) {
                    index[day, default: []].append(event)
                    guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                    day = calendar.startOfDay(for: next)
                }
            }
        }
        return index
    }

    func events(on day: Date) -> [SyncedEvent] {
        guard isAuthorized else { return [] }
        return eventsByDay[Calendar.current.startOfDay(for: day)] ?? []
    }

    /// Saves an event in the selected writable calendar.
    /// Supports optional natural time like "3pm Dentist", "10:30am Coffee", or "14:00 Review".
    @discardableResult
    func addEvent(_ raw: String, on day: Date, calendarID: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        refreshAuthorizationStatus()
        guard isAuthorized else {
            lastError = "Allow Calendar access to save there."
            return false
        }
        guard let targetCalendar = store.calendar(withIdentifier: calendarID),
              targetCalendar.allowedEntityTypes.contains(.event), targetCalendar.allowsContentModifications else {
            reloadDestinations()
            lastError = "Choose an available calendar."
            return false
        }

        let parsed = Self.parseTitleAndTime(trimmed, on: day)
        let event = EKEvent(eventStore: store)
        event.calendar = targetCalendar
        event.title = parsed.title
        if let start = parsed.start {
            event.isAllDay = false
            event.startDate = start
            event.endDate = start.addingTimeInterval(60 * 60)
        } else if let interval = Calendar.current.dateInterval(of: .day, for: day) {
            event.isAllDay = true
            event.startDate = interval.start
            event.endDate = interval.end
        } else {
            lastError = "Couldn’t determine the event date."
            return false
        }

        do {
            try store.save(event, span: .thisEvent, commit: true)
            lastError = nil
            reload()
            return true
        } catch {
            lastError = "Couldn’t save to Calendar."
            return false
        }
    }

    @discardableResult
    func removeEvent(_ synced: SyncedEvent) -> Bool {
        refreshAuthorizationStatus()
        guard isAuthorized else {
            lastError = "Allow Calendar access to delete this event."
            return false
        }
        guard synced.isEditable, let targetCalendar = store.calendar(withIdentifier: synced.calendarID),
              targetCalendar.allowsContentModifications else {
            reload()
            lastError = "This event is no longer editable."
            return false
        }
        let windowStart = synced.startDate.addingTimeInterval(-60)
        let windowEnd = synced.startDate.addingTimeInterval(60)
        let predicate = store.predicateForEvents(withStart: windowStart, end: windowEnd, calendars: [targetCalendar])
        let occurrence = store.events(matching: predicate).first {
            $0.eventIdentifier == synced.eventIdentifier && $0.startDate == synced.startDate
        }
        guard let event = occurrence ?? store.event(withIdentifier: synced.eventIdentifier),
              event.startDate == synced.startDate, event.calendar?.calendarIdentifier == synced.calendarID else {
            reload()
            lastError = "This event changed. Check the agenda and try again."
            return false
        }
        do {
            try store.remove(event, span: .thisEvent, commit: true)
            lastError = nil
            reload()
            return true
        } catch {
            lastError = "Couldn’t remove from Calendar."
            return false
        }
    }

    // MARK: - Proactive assistant queries

    /// Timed event in progress at `now`.
    func currentEvent(at now: Date) -> SyncedEvent? {
        Self.currentEvent(in: events(on: now), at: now)
    }

    /// Next timed event that hasn't started yet today.
    func nextTimedEvent(after now: Date) -> SyncedEvent? {
        Self.nextTimedEvent(in: events(on: now), after: now)
    }

    static func currentEvent(in events: [SyncedEvent], at now: Date) -> SyncedEvent? {
        events.first { !$0.isAllDay && $0.startDate <= now && now < $0.endDate }
    }

    static func nextTimedEvent(in events: [SyncedEvent], after now: Date) -> SyncedEvent? {
        events.filter { !$0.isAllDay && $0.startDate > now }.min { $0.startDate < $1.startDate }
    }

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

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func isMeetingURL(_ url: URL) -> Bool {
        guard GoalLink.isSafeWebURL(url), let host = url.host?.lowercased() else { return false }
        return meetingHosts.contains { domain in
            host == domain || host.hasSuffix("." + domain)
        }
    }

    private static func extractLink(from event: EKEvent) -> EventLink? {
        let eventURL = event.url.flatMap { GoalLink.isSafeWebURL($0) ? $0 : nil }
        if let eventURL, isMeetingURL(eventURL) {
            return EventLink(url: eventURL, isMeeting: true)
        }
        let text = [event.location, event.notes].compactMap { $0 }.joined(separator: "\n")
        if !text.isEmpty, let linkDetector {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in linkDetector.matches(in: text, range: range) {
                if let url = match.url, isMeetingURL(url) {
                    return EventLink(url: url, isMeeting: true)
                }
            }
        }
        return eventURL.map { EventLink(url: $0, isMeeting: false) }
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
