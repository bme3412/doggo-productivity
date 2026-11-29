import AppKit
import SwiftUI

struct DockCalendar: View {
    static let width: CGFloat = 256
    static let height: CGFloat = 434

    private enum Destination: Equatable {
        case local, calendar(String)
    }

    @ObservedObject var events: CalendarEvents
    @ObservedObject var sync: CalendarSync
    @State private var drafts: [Date: String] = [:]
    @State private var chosenDestination: Destination?
    @State private var pendingRemovalID: String?

    private var calendar: Calendar { .current }
    private var day: Date { calendar.startOfDay(for: events.selected) }
    private var month: CalendarMonth? { CalendarMonth(containing: day, calendar: calendar) }

    private var destination: Destination {
        chosenDestination ?? sync.destinations.first(where: \.isDefault).map { .calendar($0.id) } ?? .local
    }

    private var destinationLabel: String {
        switch destination {
        case .local: return "On this Mac"
        case .calendar(let id): return sync.destinations.first { $0.id == id }?.label ?? "Calendar unavailable"
        }
    }

    var body: some View {
        let synced = sync.events(on: day)
        let local = events.events(on: day)
        VStack(alignment: .leading, spacing: 7) {
            monthHeader
            monthGrid
            Rectangle().fill(Theme.line).frame(height: 1)
            agendaHeader(count: synced.count + local.count)
            agenda(synced: synced, local: local)
                .id(day)
            composer
            destinations
            if let error = sync.lastError ?? events.storageError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.amberText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(error)
            }
        }
        .padding(11)
        .frame(width: Self.width, height: Self.height)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.paper)
                .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
        }
        .onAppear { sync.loadMonth(day) }
        .onChange(of: month?.interval.start) { _, _ in sync.loadMonth(day) }
        .onChange(of: day) { _, _ in
            pendingRemovalID = nil
            clearErrors()
        }
    }

    private var monthHeader: some View {
        HStack(spacing: 5) {
            Text(day.formatted(.dateTime.month(.wide).year()))
                .font(.system(size: 17, weight: .semibold, design: .serif))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            iconButton("Previous month", symbol: "chevron.left") { shiftMonth(by: -1) }
            iconButton("Next month", symbol: "chevron.right") { shiftMonth(by: 1) }
        }
        .frame(height: 26)
    }

    private var monthGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        let weekdays = Array(symbols[first...] + symbols[..<first])
        return VStack(spacing: 4) {
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(weekdays.indices, id: \.self) { index in
                    Text(weekdays[index])
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(height: 14)
                }
            }
            .accessibilityHidden(true)
            LazyVGrid(columns: columns, spacing: 1) {
                ForEach(month?.days ?? [], id: \.self, content: dayCell)
            }
        }
    }

    private func dayCell(_ date: Date) -> some View {
        let synced = sync.events(on: date)
        let local = events.events(on: date)
        let selected = calendar.isDate(date, inSameDayAs: day)
        let today = calendar.isDateInToday(date)
        let currentMonth = calendar.isDate(date, equalTo: day, toGranularity: .month)
        let color = synced.first.map { Color(hex: $0.colorHex) } ?? (!local.isEmpty ? Theme.trail : nil)
        return Button { events.selected = date } label: {
            VStack(spacing: 0) {
                Text(calendar.component(.day, from: date).formatted())
                    .font(.system(size: 11, weight: selected || today ? .bold : .medium).monospacedDigit())
                Circle().fill(color.map { selected ? Color.white : $0 } ?? .clear)
                    .frame(width: 3, height: 3)
            }
            .foregroundStyle(selected ? Color.white : currentMonth ? Theme.ink : Theme.muted)
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .background(selected ? Theme.trail : .clear, in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                if today && !selected { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.trail) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityValue(eventCountLabel(synced.count + local.count))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func shiftMonth(by amount: Int) {
        guard let start = month?.interval.start,
              let next = calendar.date(byAdding: .month, value: amount, to: start) else { return }
        let now = Date()
        events.selected = calendar.startOfDay(for: calendar.isDate(now, equalTo: next, toGranularity: .month) ? now : next)
    }

    private func agendaHeader(count: Int) -> some View {
        HStack(spacing: 6) {
            Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if count > 0 {
                Text(eventCountLabel(count))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !calendar.isDateInToday(day) {
                Button("Today") { events.selected = calendar.startOfDay(for: Date()) }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.trail)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Theme.trail.opacity(0.1), in: Capsule())
                    .buttonStyle(.plain)
                    .help("Jump to today")
            }
        }
        .frame(height: 24)
    }

    private func eventCountLabel(_ count: Int) -> String { count == 1 ? "1 event" : "\(count) events" }

    @ViewBuilder
    private func agenda(synced: [CalendarSync.SyncedEvent], local: [CalendarEvents.Event]) -> some View {
        if synced.isEmpty && local.isEmpty {
            Text("No events scheduled")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
        } else {
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(synced, content: syncedRow)
                    ForEach(local) { item in
                        eventRow(id: item.id.uuidString, title: item.title, detail: "On this Mac", color: Theme.sage) {
                            clearErrors()
                            events.remove(item.id)
                        }
                    }
                }
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: .infinity)
        }
    }

    private func syncedRow(_ item: CalendarSync.SyncedEvent) -> some View {
        eventRow(id: item.id, title: item.title, detail: "\(scheduleLabel(item)) · \(item.calendarTitle)",
                 color: Color(hex: item.colorHex), link: item.link, remove: item.isEditable ? {
            clearErrors()
            sync.removeEvent(item)
        } : nil)
    }

    private func scheduleLabel(_ item: CalendarSync.SyncedEvent) -> String {
        if item.isAllDay { return "All day" }
        let endOfDay = calendar.dateInterval(of: .day, for: day)?.end ?? day
        let startsEarlier = item.startDate < day
        let endsLater = item.endDate > endOfDay
        if startsEarlier && endsLater { return "Continues all day" }
        if startsEarlier { return "Until \(item.endDate.formatted(date: .omitted, time: .shortened))" }
        if endsLater { return "From \(item.timeLabel)" }
        if item.endDate <= item.startDate { return item.timeLabel }
        return (item.startDate..<item.endDate).formatted(.interval.hour().minute())
    }

    private func eventRow(id: String, title: String, detail: String, color: Color,
                          link: CalendarSync.EventLink? = nil, remove: (() -> Void)?) -> some View {
        HStack(spacing: 7) {
            Capsule().fill(color).frame(width: 3, height: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .help(title)
                if pendingRemovalID == id, let remove {
                    HStack(spacing: 10) {
                        Text("Delete event?").foregroundStyle(Theme.muted)
                        Spacer(minLength: 0)
                        Button("Cancel") { pendingRemovalID = nil }
                            .foregroundStyle(Theme.ink)
                        Button("Delete", role: .destructive) {
                            pendingRemovalID = nil
                            remove()
                        }
                        .foregroundStyle(.red)
                        .accessibilityLabel("Confirm delete \(title)")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.plain)
                } else {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .help(detail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if pendingRemovalID != id {
                if let link {
                    let label = [link.label, link.url.host].compactMap { $0 }.joined(separator: " · ")
                    iconButton(label, symbol: link.isMeeting ? "video" : "arrow.up.right", color: Theme.trail) {
                        if GoalLink.isSafeWebURL(link.url) { NSWorkspace.shared.open(link.url) }
                    }
                }
                if remove != nil {
                    iconButton("Delete \(title)", symbol: "trash", color: Theme.muted) { pendingRemovalID = id }
                }
            }
        }
        .padding(.horizontal, 7)
        .frame(minHeight: 35)
        .background(Color.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
    }

    private var composer: some View {
        let date = day
        let draft = Binding(get: { drafts[date] ?? "" }, set: { value in
            // Keep the destination stable if a calendar changes while the user is typing.
            if !value.isEmpty, chosenDestination == nil { chosenDestination = destination }
            drafts[date] = value.isEmpty ? nil : value
        })
        return HStack(spacing: 6) {
            DockField(text: draft, placeholder: destination == .local ? "Add local event" : "Add event, e.g. 3pm Sync") {
                save(draft.wrappedValue, on: date)
            }
            .accessibilityLabel("New calendar event")
            Button { save(draft.wrappedValue, on: date) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 22, height: 22)
                    .background(Theme.trail, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Save event")
            .help("Save event")
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
    }

    private var destinations: some View {
        HStack(spacing: 4) {
            if sync.destinations.isEmpty, destination == .local {
                Label("On this Mac", systemImage: "internaldrive")
                    .foregroundStyle(Theme.muted)
            } else {
                Menu {
                    destinationButton("On this Mac", value: .local)
                    ForEach(sync.destinations) { target in
                        destinationButton(target.label, value: .calendar(target.id))
                    }
                } label: {
                    Text("Save to \(destinationLabel)")
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .foregroundStyle(Theme.trail)
                .accessibilityLabel("Save to \(destinationLabel)")
                .help("Choose where to save this event")
            }
            Spacer(minLength: 0)
            if !sync.isAuthorized {
                Button(sync.status == .denied ? "Calendar Privacy" : "Connect Calendar") {
                    clearErrors()
                    if sync.status == .denied { sync.openPrivacySettings() }
                    else { sync.requestAccess() }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.trail)
                .disabled(sync.requestingAccess)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .frame(height: 22)
    }

    private func destinationButton(_ title: String, value: Destination) -> some View {
        Button {
            chosenDestination = value
            clearErrors()
        } label: {
            if value == destination { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }

    private func save(_ raw: String, on date: Date) {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        clearErrors()
        switch destination {
        case .local:
            if events.add(raw, on: date) { drafts[date] = nil }
        case .calendar(let id):
            if sync.addEvent(raw, on: date, calendarID: id) { drafts[date] = nil }
        }
    }

    private func clearErrors() {
        sync.clearError()
        events.clearError()
    }

    private func iconButton(_ label: String, symbol: String, color: Color = Theme.ink,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 23, height: 23)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}
