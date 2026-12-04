import AppKit
import Combine

enum Mood: Hashable {
    case nap, sigh, fetch, bark, awake
    case stretch, excited, drowsy, happy, mopey, alert, coverEyes, walking, petting, wag
    case highFive, celebrate
    case cuddle, playBow, dance, zoomies
    case spin, beg, rollOver, playDead
    case lieQuiet, groove
}

enum NudgeAction: Equatable {
    case dismiss
    case snooze(Int)
    case closeTab(String)
    case openWarden
    case openWebsites
    case openAccessories
    case openTricks
    case coachBreak
    case openLibrary
    case openSettings
    case openGoals
    case openMyDogs
    case reviewGoalStep(GoalStepReference)
    case postponeGoalCheckIn(GoalStepReference)
    case highFive
    case openCalendarDock
    case openCalendarLink(URL)
    case meetingReady
    case endWalkAndJoin(URL?)
    case forceFocusWalk
    case captureFollowUp(String)
    case positiveAck
    case openRedirect(NudgeLink, closeHost: String?)
}

struct Nudge: Equatable, Identifiable {
    let id = UUID()
    var mood: Mood
    var action: String          // stage direction, e.g. "lets out a long sigh"
    var badge: String? = nil    // optional context pill, e.g. "5 visits · 18m wasted today"
    var text: String
    var link: NudgeLink? = nil  // clickable hyperlink inside the speech bubble
    var hasTail: Bool = false   // speech bubble tail anchored to the guide dog
    var primary: (label: String, action: NudgeAction)
    var secondary: (label: String, action: NudgeAction)? = nil

    var goalStep: GoalStepReference? {
        if case .reviewGoalStep(let reference) = primary.action { return reference }
        return nil
    }

    var usesSpeechTail: Bool { hasTail || goalStep != nil }

    static func == (a: Nudge, b: Nudge) -> Bool { a.id == b.id }
}

enum PanelPage: Equatable { case warden, weeklyReport, accessories, coach, nextStep, tricks }

enum Overlay: Equatable {
    case none
    case bubble(Nudge)
    case menu
    case panel(PanelPage)
}

/// Which companion panel, if any, is open under the dogs.
enum CompanionDock: Equatable {
    case todos
    case calendar
}

/// The review form retains its draft while its closing animation runs.
@MainActor
final class TranscriptDraft: ObservableObject {
    @Published var record: TranscriptRecord

    init(_ record: TranscriptRecord) {
        self.record = record
    }
}

/// Single source of truth for the companion.
@MainActor
final class AppState: ObservableObject {
    @Published var level: Strictness = Prefs.level {
        didSet { Prefs.level = level }
    }
    @Published var roamEnabled: Bool = Prefs.roamEnabled {
        didSet {
            Prefs.roamEnabled = roamEnabled
            if !roamEnabled { roamer.returnHome() }
        }
    }
    @Published var seasonalOutfits: Bool = Prefs.seasonalOutfits {
        didSet { Prefs.seasonalOutfits = seasonalOutfits }
    }
    @Published var dogSounds: Bool = Prefs.dogSounds {
        didSet {
            Prefs.dogSounds = dogSounds
            if dogSounds { sounds.play(.yip) }
        }
    }
    @Published var coachReminders: Bool = Prefs.coachReminders {
        didSet { Prefs.coachReminders = coachReminders }
    }
    @Published var calendarAssistant: Bool = Prefs.calendarAssistant {
        didSet { Prefs.calendarAssistant = calendarAssistant }
    }
    @Published var overlay: Overlay = .none {
        didSet {
            if overlay != .none { cancelPairPlay() }
            updateMood()
        }
    }
    @Published private(set) var menuDogID: UUID?
    @Published private(set) var mood: Mood = .nap
    @Published private(set) var moodChangedAt = Date()
    @Published private(set) var pairPlay: PairPlayEvent?
    @Published private(set) var focusStreak = 0
    @Published private(set) var bestFocusStreak = Prefs.bestFocusStreak
    @Published private(set) var accessory = Prefs.accessory
    @Published private(set) var report: WeeklyReport?
    @Published private(set) var remindedGoalStep: GoalStepReference?
    @Published private(set) var animationsPaused = false
    @Published var dock: CompanionDock?
    @Published var pendingTodoDraft: String?

    // Archivist draft
    @Published var draftText = ""
    @Published var draftSource = ""
    @Published private(set) var draft: TranscriptDraft?
    @Published private(set) var isOrganizing = false
    @Published private(set) var organizeError: String?
    @Published private(set) var showingTranscriptImport = false
    @Published private(set) var filedTranscriptID: Int64?
    @Published var requestedTranscriptID: Int64?

    let tracker: ActivityTracker
    let library: LibraryStore
    let phoneLibrary: LibraryPhoneSync
    let goalBook: GoalBook
    let appearance: DogAppearance
    let dailyTodos: DailyTodos
    let roamer = DogRoamer()
    let signals = ContextSignals()
    private let sounds = DogSounds()
    /// The guide dog is carrying the fetch ball home.
    @Published var carryingBall = false
    /// Set by the app delegate, which owns the ball window.
    var startFetch: (() -> Void)?
    /// Set by the dog view while the pointer rests on a dog, so roaming waits for the petting to end.
    var isPetting = false {
        didSet { if isPetting != oldValue, !isPetting { updateMood() } }
    }
    private var awaySince: Date?
    /// The day you first met the dogs, for their anniversary hat and greeting.
    let firstDay: Date?
    private var nextStrollAt = Date().addingTimeInterval(.random(in: 240...540))
    let calendarEvents: CalendarEvents
    let calendarSync: CalendarSync

    var openLibraryWindow: (() -> Void)?
    var openSettingsWindow: (() -> Void)?
    var openGoalsWindow: (() -> Void)?
    var openMyDogsWindow: (() -> Void)?
    var openWebsitesWindow: (() -> Void)?
    var canShowGoalReminders: () -> Bool = { true }

    private var barkTask: Task<Void, Never>?
    private var bubbleTask: Task<Void, Never>?
    private var reactionTask: Task<Void, Never>?
    private var organizeTask: Task<Void, Never>?
    private var redirectTask: Task<Void, Never>?
    private var pairPlayTask: Task<Void, Never>?
    private var pairPlayScheduler: Task<Void, Never>?
    private var lastPairPlayKind: PairPlayKind?
    private var recentRedirectKeys: [String] = []
    private var reaction: Mood?
    private var temperament = WeeklyTemperament.steady
    private var isLate = FocusCalendar.evening(for: Date()) != nil
    private var isDoomscrolling = false
    private var previousBundle: String?
    private var lastCoachReminder: TimeInterval = 0
    private var streakCheck: (day: String, qualified: Bool)?
    private var runwayNotified: Set<String> = []
    private var wrapNotified: Set<String> = []
    private var panelVisible = true
    private var sessionActive = true

    init() {
        tracker = ActivityTracker()
        let libraryURL = Prefs.supportDirectory.appendingPathComponent("library.sqlite")
        let phone = LibraryPhoneSync(databaseURL: libraryURL)
        phoneLibrary = phone
        library = LibraryStore(url: libraryURL, onSave: phone.refresh)
        goalBook = GoalBook()
        appearance = DogAppearance()
        dailyTodos = DailyTodos()
        calendarEvents = CalendarEvents()
        calendarSync = CalendarSync()
        if Prefs.firstDay == nil {
            Prefs.firstDay = ActivityTracker.earliestSavedDay() ?? ActivityTracker.dayString(Date())
        }
        firstDay = Prefs.firstDay.flatMap(ActivityTracker.dayDate)
        tracker.onStreak = { [weak self] event in self?.handleStreak(event) }
        tracker.onDistractionThreshold = { [weak self] event in self?.handleDistractionThreshold(event) ?? false }
        tracker.onSample = { [weak self] sample in self?.handleActivity(sample) }
        tracker.onWalkFinished = { [weak self] walk in self?.walkFinished(walk) }
        dailyTodos.onCompleted = { [weak self] item in self?.completeSource(of: item) }
        roamer.canMove = { [weak self] forced in self?.canRoam(forced: forced) ?? false }
        roamer.onMovingChanged = { [weak self] in self?.updateMood() }
        signals.onChange = { [weak self] change in self?.contextChanged(change) }
        phone.refresh()
        refreshFocusHistory(at: Date())
        if accessory.requiredDays > bestFocusStreak { accessory = .classic }
        updateMood()
        tracker.start()
        scheduleNextPairPlay(initial: true)
    }

    private func updateMood() {
        let new: Mood
        if case .bubble(let nudge) = overlay { new = nudge.mood }
        else if reaction == .celebrate { new = .celebrate }
        else if signals.isOnCall && tracker.walk == nil { new = .lieQuiet }
        else if tracker.walk != nil || roamer.isMoving { new = .walking }
        else if let reaction { new = reaction }
        else if overlay != .none { new = .awake }
        else if isDoomscrolling { new = .coverEyes }
        else if signals.battery?.isLow == true { new = .drowsy }
        else if signals.isMusicPlaying { new = .groove }
        else if isLate { new = .drowsy }
        else {
            switch temperament {
            case .steady: new = .nap
            case .happy: new = .happy
            case .mopey: new = .mopey
            }
        }
        if new != mood {
            mood = new
            moodChangedAt = Date()
        }
    }

    // MARK: - Interaction

    func toggleDock(_ choice: CompanionDock) {
        dock = dock == choice ? nil : choice
    }

    func dogTapped(_ dogID: UUID? = nil) {
        if mood == .highFive { perform(.highFive); return }
        let id = dogID ?? appearance.guide.id
        switch overlay {
        case .none:
            menuDogID = id
            overlay = .menu
        case .menu where id != (menuDogID ?? appearance.guide.id):
            menuDogID = id
        default:
            overlay = .none
        }
    }

    func perform(_ action: NudgeAction) {
        barkTask?.cancel()
        bubbleTask?.cancel()
        switch action {
        case .dismiss:
            redirectTask?.cancel()
            redirectTask = nil
            overlay = .none
        case .snooze(let minutes):
            tracker.snooze(minutes: minutes)
            overlay = .none
        case .closeTab(let host):
            tracker.closeDistractingTab(on: host)
            overlay = .none
        case .openWarden:
            overlay = .panel(.warden)
        case .openWebsites:
            overlay = .none
            openWebsitesWindow?()
        case .openAccessories:
            overlay = .panel(.accessories)
        case .openTricks:
            overlay = .panel(.tricks)
        case .coachBreak:
            takeCoachBreak()
        case .openLibrary:
            overlay = .none
            openLibraryWindow?()
        case .openSettings:
            overlay = .none
            openSettingsWindow?()
        case .openGoals:
            overlay = .none
            openGoalsWindow?()
        case .openMyDogs:
            overlay = .none
            openMyDogsWindow?()
        case .reviewGoalStep(let reference):
            remindedGoalStep = reference
            overlay = .panel(.nextStep)
        case .postponeGoalCheckIn(let reference):
            if goalBook.setCheckIn(Date().addingTimeInterval(60 * 60), for: reference) {
                overlay = .none
            } else {
                remindedGoalStep = reference
                overlay = .panel(.nextStep)
            }
        case .highFive:
            overlay = .none
            react(.celebrate, for: 2.5)
        case .openCalendarDock:
            overlay = .none
            calendarEvents.selected = Calendar.current.startOfDay(for: Date())
            dock = .calendar
            react(.wag, for: 2.5)
        case .openCalendarLink(let url):
            overlay = .none
            if GoalLink.isSafeWebURL(url) {
                NSWorkspace.shared.open(url)
            }
            react(.celebrate, for: 3)
        case .endWalkAndJoin(let url):
            overlay = .none
            endFocusWalk()
            if let url, GoalLink.isSafeWebURL(url) { NSWorkspace.shared.open(url) }
            react(.celebrate, for: 3)
        case .forceFocusWalk:
            startFocusWalk(fittingMeetings: false)
        case .meetingReady:
            overlay = .none
            react(.wag, for: 3)
        case .captureFollowUp(let title):
            overlay = .none
            if !dailyTodos.add("Follow up: \(title)", source: .meeting(title: title)) {
                pendingTodoDraft = "Follow up: \(title) — "
            }
            dock = .todos
            react(.wag, for: 2.5)
        case .positiveAck:
            overlay = .none
            react(.wag, for: 2.5)
        case .openRedirect(let link, let closeHost):
            if let host = closeHost {
                tracker.closeDistractingTab(on: host)
            }
            switch link.destination {
            case .url(let url):
                overlay = .none
                if GoalLink.isSafeWebURL(url) {
                    NSWorkspace.shared.open(url)
                }
                react(.celebrate, for: 3)
            case .libraryTranscript(let id):
                overlay = .none
                requestedTranscriptID = id
                openLibraryWindow?()
                react(.celebrate, for: 3)
            case .goalStep(let reference):
                remindedGoalStep = reference
                overlay = .panel(.nextStep)
                react(.wag, for: 2.5)
            }
        }
    }

    func todoCompleted(allDone: Bool) {
        react(allDone ? .celebrate : .wag, for: allDone ? 3 : 2.2)
    }

    func finishGoalStep(_ reference: GoalStepReference) {
        guard let step = goalBook.setStatus(.done, for: reference) else { return }
        barkTask?.cancel()
        showReminder(mood: .highFive, action: "raises a paw", text: "“\(step.title)” is done.",
                     primary: ("High five", .highFive))
    }

    // MARK: - Daily routine and reactions

    func setPanelVisible(_ visible: Bool) {
        panelVisible = visible
        if !visible { cancelPairPlay() }
        updateAnimationPause()
    }

    func handleDayRollover(at date: Date = Date()) {
        runwayNotified.removeAll()
        wrapNotified.removeAll()
        dailyTodos.rollIfNeeded(now: date)
        calendarEvents.rollDayIfNeeded(now: date)
        calendarSync.reload()
    }

    private func updateAnimationPause() {
        let paused = !panelVisible || !sessionActive
        if animationsPaused != paused {
            animationsPaused = paused
        }
    }

    func sessionBecameActive() {
        sessionActive = true
        updateAnimationPause()
        tracker.setSessionActive(true)
        if markFirstGreeting(at: Date()) { react(.excited, for: 5) }
    }

    func sessionBecameInactive() {
        sessionActive = false
        updateAnimationPause()
        cancelPairPlay()
        tracker.setSessionActive(false)
        previousBundle = nil
        isDoomscrolling = false
        lastCoachReminder = 0
    }

    func wokeUp() {
        sessionActive = true
        updateAnimationPause()
        tracker.setSessionActive(true)
        let firstGreeting = markFirstGreeting(at: Date()) || reaction == .excited
        react(.stretch, for: 3, then: firstGreeting ? .excited : nil)
    }

    private func markFirstGreeting(at date: Date) -> Bool {
        let day = ActivityTracker.dayString(date)
        guard Prefs.lastGreetingDay != day else { return false }
        Prefs.lastGreetingDay = day
        return true
    }

    private func react(_ mood: Mood, for seconds: Double, then next: Mood? = nil) {
        if mood == .celebrate { playSound(.yip) }
        cancelPairPlay()
        reactionTask?.cancel()
        reaction = mood
        updateMood()
        reactionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            if let next { react(next, for: 5) }
            else {
                reaction = nil
                updateMood()
            }
        }
    }

    private func handleActivity(_ sample: ActivitySample) {
        let evening = FocusCalendar.evening(for: sample.date)
        isLate = evening != nil
        signals.poll(frontmostBundleID: sample.bundleID,
                     inMeeting: calendarAssistant && calendarSync.currentEvent(at: sample.date) != nil)
        updateRoaming(sample)
        isDoomscrolling = sample.isDistracting && tracker.streakSeconds >= Double(Prefs.sighMinutes) * 60
        if sample.closedDistraction {
            if case .bubble(let nudge) = overlay {
                switch nudge.primary.action {
                case .closeTab, .openRedirect(_, closeHost: .some):
                    perform(.dismiss)
                default:
                    break
                }
            }
            tracker.resetStreak()
            react(.wag, for: 4)
        } else if let bundle = sample.bundleID, bundle != previousBundle,
                  Self.isCodeEditor(bundle), reaction == nil {
            react(.alert, for: 6)
        }
        previousBundle = sample.bundleID

        refreshFocusHistory(at: sample.date)
        updateMood()
        if tracker.deskSeconds < lastCoachReminder { lastCoachReminder = 0 }
        // Stay out of the way on a call: no bubbles, reminders, or nudges until it ends.
        guard sample.isActive, overlay == .none, !signals.isOnCall else { return }
        if tracker.walk != nil {
            // Walks stay quiet except for a meeting that is about to start.
            if calendarAssistant { _ = checkMeetingDuringWalk(at: sample.date) }
            return
        }

        if calendarAssistant, checkCalendarAssistant(at: sample.date) { return }

        let reminders = Prefs.goalReminders
        let timeAvailable = canShowGoalReminders() && sample.bundleID != Bundle.main.bundleIdentifier
            ? reminders.timeRemaining(at: sample.date) : nil
        if timeAvailable != nil, let next = goalBook.takeDueCheckIn(at: sample.date) {
            showGoalReminder(next, at: sample.date, scheduled: true)
            return
        }
        if deliverWeeklyReportIfDue(at: sample.date) { return }
        if celebrateAnniversaryIfDue(at: sample.date) { return }
        if let evening {
            let key = ActivityTracker.dayString(evening)
            if Prefs.lastBedtimeEvening != key {
                Prefs.lastBedtimeEvening = key
                let time = sample.date.formatted(.dateTime.hour().minute())
                showReminder(mood: .drowsy, action: "yawns", badge: time, text: "We should get some sleep.")
                return
            }
        }
        if let timeAvailable, reminders.automatic, Prefs.lastGoalReminderDay != ActivityTracker.dayString(sample.date),
           let next = goalStepToSuggest(fitting: timeAvailable, at: sample.date) {
            showGoalReminder(next, at: sample.date, scheduled: false)
            return
        }
        if coachReminders { remindAtDesk() }
    }

    private func checkMeetingDuringWalk(at date: Date) -> Bool {
        guard calendarSync.isAuthorized, let upcoming = calendarSync.upcomingRunwayEvent(at: date),
              !runwayNotified.contains(upcoming.id) else { return false }
        runwayNotified.insert(upcoming.id)
        let minutes = max(1, Int(ceil(upcoming.startDate.timeIntervalSince(date) / 60)))
        let meetingURL = upcoming.link.flatMap { $0.isMeeting ? $0.url : nil }
        overlay = .bubble(Nudge(
            mood: .alert,
            action: "stops mid-walk",
            badge: upcoming.timeLabel,
            text: "“\(upcoming.title)” starts in \(minutes) min. Time to head back.",
            primary: meetingURL.map { _ in ("End walk & join", .endWalkAndJoin(meetingURL)) } ?? ("End walk", .endWalkAndJoin(nil)),
            secondary: ("Keep walking", .dismiss)
        ))
        autoDismiss(after: 45)
        return true
    }

    private func checkCalendarAssistant(at date: Date) -> Bool {
        guard calendarSync.isAuthorized else { return false }

        if let upcoming = calendarSync.upcomingRunwayEvent(at: date),
           !runwayNotified.contains(upcoming.id) {
            runwayNotified.insert(upcoming.id)
            let minutes = max(1, Int(ceil(upcoming.startDate.timeIntervalSince(date) / 60)))
            let primary: (String, NudgeAction) = upcoming.link.map { ($0.label, .openCalendarLink($0.url)) }
                ?? ("I’m ready", .meetingReady)
            overlay = .bubble(Nudge(
                mood: .alert,
                action: "perks up for your next event",
                badge: upcoming.timeLabel,
                text: "“\(upcoming.title)” starts in \(minutes) min.",
                primary: primary,
                secondary: ("Dismiss", .dismiss)
            ))
            autoDismiss(after: 45)
            return true
        }

        if let ended = calendarSync.recentlyEndedEvent(at: date),
           !wrapNotified.contains(ended.id) {
            wrapNotified.insert(ended.id)
            overlay = .bubble(Nudge(
                mood: .happy,
                action: "checks in after your meeting",
                text: "“\(ended.title)” just wrapped. Any follow-up?",
                primary: ("Add follow-up", .captureFollowUp(ended.title)),
                secondary: ("All clear", .positiveAck)
            ))
            autoDismiss(after: 35)
            return true
        }

        let hour = Calendar.current.component(.hour, from: date)
        let todayKey = ActivityTracker.dayString(date)
        if hour >= 6, hour < 12, Prefs.lastMorningBriefDay != todayKey,
           let shape = calendarSync.dayShape(at: date) {
            Prefs.lastMorningBriefDay = todayKey
            let countLabel = shape.eventCount == 1 ? "1 event today" : "\(shape.eventCount) events today"
            let text: String
            if let start = shape.bestBlockStart, let end = shape.bestBlockEnd, shape.bestBlockMinutes >= 45 {
                let startText = start.formatted(date: .omitted, time: .shortened)
                let endText = end.formatted(date: .omitted, time: .shortened)
                text = "Clearest open block: \(startText) – \(endText)."
            } else {
                text = "Packed day. Take quick breathers between events."
            }
            overlay = .bubble(Nudge(
                mood: .happy,
                action: "looks over today’s calendar",
                badge: countLabel,
                text: text,
                primary: ("View calendar", .openCalendarDock)
            ))
            autoDismiss(after: 30)
            return true
        }

        return false
    }

    private func goalStepToSuggest(fitting seconds: TimeInterval, at date: Date = Date()) -> NextGoalStep? {
        func fits(_ candidate: NextGoalStep) -> Bool {
            let minutes = GoalStep.validEstimate(candidate.step.estimatedMinutes) ?? 1
            return Double(minutes) * 60 <= seconds && goalBook.isInTimeWindow(candidate.reference, at: date)
        }
        if let pinned = goalBook.next {
            return pinned.checkInAt == nil && fits(pinned) ? pinned : nil
        }
        return goalBook.firstPending(matching: fits)
    }

    private func showGoalReminder(_ next: NextGoalStep, at date: Date, scheduled: Bool) {
        if !scheduled {
            Prefs.lastGoalReminderDay = ActivityTracker.dayString(date)
        }
        let text = [next.step.title, next.step.estimateLabel].compactMap { $0 }.joined(separator: "\n")
        let action = scheduled ? "checks in on \(next.goalTitle)" : "suggests a step for \(next.goalTitle)"
        let secondary: (String, NudgeAction) = scheduled ? ("In an hour", .postponeGoalCheckIn(next.reference)) : ("Not today", .dismiss)
        overlay = .bubble(Nudge(mood: .alert, action: action, text: text,
                                primary: ("See step", .reviewGoalStep(next.reference)), secondary: secondary))
        autoDismiss(after: 30)
    }

    private static func isCodeEditor(_ bundle: String) -> Bool {
        let id = bundle.lowercased()
        return ["com.apple.dt.xcode", "com.microsoft.vscode", "com.microsoft.vscodeinsiders",
                "com.todesktop.230313mzl4w4u92", "dev.zed.zed", "com.sublimetext.4", "com.sublimetext.3",
                "com.panic.nova", "com.exafunction.windsurf", "org.vim.macvim", "org.vim.vim"].contains(id)
            || id.hasPrefix("com.jetbrains.")
    }

    // MARK: - Focus history and walks

    func wear(_ accessory: Accessory) {
        guard accessory.requiredDays <= bestFocusStreak else { return }
        self.accessory = accessory
        Prefs.accessory = accessory
    }

    private func refreshFocusHistory(at date: Date) {
        temperament = WeeklyTemperament(days: tracker.recentDays(through: date, count: 7))
        let day = tracker.today.date
        let qualified = tracker.today.focus?.metDailyTarget ?? false
        guard streakCheck?.day != day || streakCheck?.qualified != qualified else { return }
        streakCheck = (day, qualified)
        focusStreak = tracker.focusStreak(through: date)
        guard focusStreak > bestFocusStreak else { return }
        let previousBest = bestFocusStreak
        bestFocusStreak = focusStreak
        Prefs.bestFocusStreak = focusStreak
        guard overlay == .none, tracker.walk == nil else { return }
        if let reward = Accessory.allCases.last(where: { $0.requiredDays > previousBest && $0.requiredDays <= focusStreak }) {
            showReminder(mood: .excited, action: "does a happy dance",
                         text: "\(reward.requiredDays) focus days in a row. You earned the \(reward.title.lowercased()).",
                         primary: ("Accessories", .openAccessories))
        } else if let trick = DogTrick.learned(from: previousBest, to: focusStreak).last {
            showReminder(mood: trick.mood, action: "shows off a new trick",
                         text: "\(trick.requiredStreak) focus days in a row. I learned to \(trick.title.lowercased())!",
                         primary: ("Tricks", .openTricks))
        }
    }

    func showWeeklyReport(previous: Bool = false, at date: Date = Date()) {
        report = tracker.weeklyReport(at: date, previous: previous)
        if !previous, FocusCalendar.reportIsDue(at: date), let report {
            Prefs.lastReportWeek = ActivityTracker.dayString(report.start)
        }
        overlay = .panel(.weeklyReport)
    }

    private func deliverWeeklyReportIfDue(at date: Date) -> Bool {
        guard FocusCalendar.reportIsDue(at: date) else { return false }
        let week = ActivityTracker.dayString(FocusCalendar.weekStart(containing: date))
        guard Prefs.lastReportWeek != week else { return false }
        let summary = tracker.weeklyReport(at: date, previous: false)
        guard summary.webSeconds > 0 || (summary.longestStretch ?? 0) > 0 else { return false }
        Prefs.lastReportWeek = week
        report = summary
        overlay = .panel(.weeklyReport)
        return true
    }

    func startFocusWalk() {
        startFocusWalk(fittingMeetings: true)
    }

    /// Starts a walk, shortening it to end before the next meeting when the calendar assistant is on.
    private func startFocusWalk(fittingMeetings: Bool) {
        let now = Date()
        let meeting = fittingMeetings && calendarAssistant ? calendarSync.nextTimedEvent(after: now) : nil
        let plan = FocusWalk.plan(at: now, nextMeetingStart: meeting?.startDate)
        if case .tooClose(let minutes) = plan, let meeting {
            overlay = .bubble(Nudge(
                mood: .alert, action: "glances at the calendar",
                text: "“\(meeting.title)” starts in \(minutes) min. Let’s walk after it.",
                primary: ("OK", .dismiss), secondary: ("Walk anyway", .forceFocusWalk)
            ))
            autoDismiss(after: 18)
            return
        }
        barkTask?.cancel()
        bubbleTask?.cancel()
        redirectTask?.cancel()
        redirectTask = nil
        cancelPairPlay()
        overlay = .none
        if case .shortened(let duration) = plan, let meeting {
            tracker.startWalk(at: now, duration: duration)
            let minutes = Int(duration / 60)
            showReminder(mood: .walking, action: "picks a shorter route",
                         text: "A \(minutes)-minute walk, back before “\(meeting.title)”.")
            autoDismiss(after: 6)
        } else {
            tracker.startWalk(at: now)
        }
        if roamEnabled { roamer.start(.walkPace) }
        updateMood()
    }

    func endFocusWalk() {
        if roamer.behavior == .walkPace { roamer.returnHome() }
        tracker.endWalk()
        if overlay == .menu { overlay = .none }
        updateMood()
    }

    private func walkFinished(_ walk: FocusWalk) {
        if roamer.behavior == .walkPace { roamer.returnHome() }
        if overlay == .none {
            showReminder(mood: .wag, action: "wags after the walk", text: "That’s \(walk.minutes) minutes. Good walk!")
        } else {
            react(.wag, for: 4)
        }
    }

    // MARK: - Today list

    /// Send a Library to-do to today's list. Returns false when the list is full or can't be saved.
    @discardableResult
    func addLibraryTodoToToday(id: Int64, todo: String) -> Bool {
        addToToday(todo, source: .library(id: id, todo: todo))
    }

    /// Send a goal step to today's list. Returns false when the list is full or can't be saved.
    @discardableResult
    func addGoalStepToToday(_ reference: GoalStepReference, title: String) -> Bool {
        addToToday(title, source: .goalStep(reference))
    }

    private func addToToday(_ title: String, source: DailyTodos.Source) -> Bool {
        guard dailyTodos.add(title, source: source) else { return false }
        dock = .todos
        react(.wag, for: 2)
        return true
    }

    private func completeSource(of item: DailyTodos.Item) {
        switch item.source {
        case .library(let id, let todo):
            guard var record = library.records.first(where: { $0.id == id }),
                  record.todos.contains(todo), !record.doneTodos.contains(todo) else { return }
            record.doneTodos.append(todo)
            library.update(record)
        case .goalStep(let reference):
            finishGoalStep(reference)
        case .meeting, nil:
            break
        }
    }

    // MARK: - Coach

    func takeCoachBreak() {
        tracker.resetDeskTime()
        lastCoachReminder = 0
        overlay = .none
        react(.stretch, for: 3)
    }

    private func remindAtDesk() {
        // Hold reminders during a meeting; they come back once it ends.
        if calendarAssistant, calendarSync.currentEvent(at: Date()) != nil { return }
        guard let due = CoachReminder.latest(at: tracker.deskSeconds), due.time > lastCoachReminder else { return }
        lastCoachReminder = due.time
        let atDesk = "\(Format.duration(tracker.deskSeconds)) at your Mac"
        let message = Self.coachMessage(for: due.reminder)
        showReminder(mood: message.mood, action: message.action, badge: atDesk, text: message.text,
                     primary: message.offersBreak ? ("Taking a break", .coachBreak) : ("OK", .dismiss))
    }

    /// One short sentence per reminder; the time at your Mac goes in the bubble's context line.
    nonisolated static func coachMessage(for reminder: CoachReminder) -> (mood: Mood, action: String, text: String, offersBreak: Bool) {
        switch reminder {
        case .posture: return (.alert, "perks up", "Relax your shoulders.", false)
        case .stretch: return (.stretch, "stretches", "Stretch with me?", false)
        case .stand: return (.alert, "gets to his feet", "Time to stand and move.", true)
        case .water: return (.alert, "looks up", "Water break? I’ll have some too.", false)
        case .walk: return (.alert, "waits by the door", "Walk with me?", true)
        }
    }

    private func showReminder(mood: Mood, action: String, badge: String? = nil, text: String,
                              primary: (String, NudgeAction) = ("OK", .dismiss)) {
        let later: (String, NudgeAction)? = primary.1 == .dismiss ? nil : ("Later", .dismiss)
        overlay = .bubble(Nudge(mood: mood, action: action, badge: badge, text: text, primary: primary, secondary: later))
        autoDismiss(after: 18)
    }

    // MARK: - Warden

    private func handleStreak(_ e: StreakEvent) {
        if signals.isOnCall { return }
        // Don't interrupt someone mid-paste.
        if case .panel = overlay { return }
        if case .bubble(let nudge) = overlay,
           nudge.primary.action == .highFive || nudge.goalStep != nil || (nudge.link != nil && e.kind != .bark) { return }
        tracker.countNudge()
        let seconds = Double(e.minutes) * 60
        let miles = Format.miles(forSeconds: seconds)
        let goal = Prefs.focusGoals.lazy.compactMap { goal in
            goal.equivalent(for: seconds).map { "That’s about \($0) for \(goal.name)." }
        }.first
        let comparison = goal ?? "That was a \(miles)-mile run."
        switch e.kind {
        case .sigh:
            overlay = .bubble(Nudge(mood: .sigh, action: "lets out a long sigh", badge: "\(e.host) · \(e.minutes) min",
                                    text: "I’m just going to lie here.",
                                    primary: ("Close tab", .closeTab(e.host)),
                                    secondary: ("Sorry, buddy", .dismiss)))
            autoDismiss(after: 25)
        case .fetch:
            overlay = .bubble(Nudge(mood: .fetch, action: "drops a ball at your feet", badge: "\(e.host) · \(e.minutes) min",
                                    text: "\(comparison) Fetch instead?",
                                    primary: ("Close tab and go", .closeTab(e.host)),
                                    secondary: ("5 more min (logged)", .snooze(5))))
        case .bark:
            playSound(.woof)
            barkTask?.cancel()
            overlay = .bubble(Nudge(mood: .bark, action: "barks", badge: "\(e.host) · \(e.minutes) min",
                                    text: "Woof! Closing this tab in 60 seconds.",
                                    primary: ("Close it now", .closeTab(e.host)),
                                    secondary: ("I need it (logged)", .snooze(10))))
            barkTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled, let self else { return }
                if case .bubble(let n) = self.overlay, n.mood == .bark { self.perform(.closeTab(e.host)) }
            }
        }
    }

    private func autoDismiss(after seconds: Double) {
        bubbleTask?.cancel()
        let current = overlay
        bubbleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.overlay == current else { return }
            self.overlay = .none
        }
    }

    /// For trying the moods without waiting 20 minutes.
    func demo(_ kind: NudgeKind) {
        let host = tracker.streakHost ?? tracker.currentKey ?? "reddit.com"
        let minutes: Int
        switch kind {
        case .sigh: minutes = Prefs.sighMinutes
        case .fetch: minutes = Prefs.fetchMinutes
        case .bark: minutes = Prefs.barkMinutes
        }
        handleStreak(StreakEvent(kind: kind, host: host, minutes: minutes))
    }

    // MARK: - Roaming

    private func canRoam(forced: Bool) -> Bool {
        (forced || roamEnabled)
            && overlay == .none
            && dock == nil
            && pairPlay == nil
            && reaction == nil
            && !isPetting
            && !signals.isOnCall
            && !animationsPaused
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Strolls now and then, greets you after time away, and heads home in the evening.
    private func updateRoaming(_ sample: ActivitySample) {
        guard sample.isActive else {
            if awaySince == nil { awaySince = sample.date }
            return
        }
        let returning = awaySince.map { sample.date.timeIntervalSince($0) >= 5 * 60 } ?? false
        awaySince = nil
        if isLate, let behavior = roamer.behavior, behavior != .walkPace {
            if case .fetch = behavior {} else { roamer.returnHome() }
        }
        guard roamEnabled, !isLate, tracker.walk == nil, !roamer.isRoaming, canRoam(forced: false) else { return }
        if returning {
            roamer.start(.greet(mouseX: NSEvent.mouseLocation.x))
        } else if sample.date >= nextStrollAt {
            nextStrollAt = sample.date.addingTimeInterval(.random(in: 240...540))
            roamer.start(.stroll)
        }
    }

    /// The current seasonal hat, if outfits are on.
    var headwear: SeasonalOutfit? {
        seasonalOutfits ? SeasonalOutfit.current(on: Date(), metOn: firstDay) : nil
    }

    /// Once on each anniversary of the day you met, a party and a thank-you.
    private func celebrateAnniversaryIfDue(at date: Date) -> Bool {
        let today = ActivityTracker.dayString(date)
        guard let firstDay, Prefs.lastAnniversaryDay != today,
              let years = SeasonalOutfit.yearsTogether(on: date, metOn: firstDay) else { return false }
        Prefs.lastAnniversaryDay = today
        overlay = .bubble(Nudge(
            mood: .celebrate,
            action: "wiggles in a party hat",
            badge: "Since \(firstDay.formatted(.dateTime.month(.abbreviated).day().year()))",
            text: Self.anniversaryText(years: years),
            primary: ("Good dog", .positiveAck)
        ))
        playSound(.yip)
        autoDismiss(after: 30)
        return true
    }

    nonisolated static func anniversaryText(years: Int) -> String {
        let count = years == 1 ? "One year" : "\(years) years"
        return "\(count) together today. Thanks for all the walks!"
    }

    func playSound(_ sound: DogSounds.Sound) {
        guard dogSounds, !signals.isOnCall, !animationsPaused else { return }
        sounds.play(sound)
    }

    // MARK: - Context reactions

    private func contextChanged(_ change: ContextSignals.Change) {
        switch change {
        case .callStarted:
            // Settle down quietly; a bubble left open would distract on camera.
            if case .bubble = overlay { overlay = .none }
            cancelPairPlay()
        case .callEnded:
            break
        case .musicStarted:
            if overlay == .none, reaction == nil, !signals.isOnCall, tracker.walk == nil { react(.dance, for: 6) }
        case .musicStopped:
            break
        case .batteryLow(let percent):
            if overlay == .none, !signals.isOnCall {
                showReminder(mood: .drowsy, action: "yawns",
                             text: "Battery’s at \(percent)%. Plug in?")
            }
        case .chargerConnected:
            if overlay == .none, reaction == nil, !signals.isOnCall { react(.wag, for: 3) }
        }
        updateMood()
    }

    // MARK: - Fetch

    func playFetch() {
        barkTask?.cancel()
        bubbleTask?.cancel()
        overlay = .none
        startFetch?()
    }

    /// The ball is in the air: the dog watches it, then gives chase once it lands.
    func fetchThrown() {
        barkTask?.cancel()
        bubbleTask?.cancel()
        overlay = .none
        // Any stroll in progress pauses for the reaction, then the chase takes over from where the dog is.
        react(.alert, for: FetchThrow.flightTime)
    }

    func fetchReturned() {
        react(.celebrate, for: 2.5)
    }

    /// Try a mood: start a stroll or greeting right away.
    func demoRoam(_ behavior: DogRoamer.Behavior) {
        overlay = .none
        roamer.reset()
        roamer.start(behavior, forced: true)
    }

    // MARK: - Tricks

    var unlockedTricks: [DogTrick] { DogTrick.unlocked(bestStreak: bestFocusStreak) }

    /// Perform a learned trick. The buddy dog copies it a moment later.
    /// `preview` lets the Try a mood menu show a trick before it's learned.
    func performTrick(_ trick: DogTrick, preview: Bool = false) {
        guard preview || unlockedTricks.contains(trick) else { return }
        barkTask?.cancel()
        bubbleTask?.cancel()
        overlay = .none
        react(trick.mood, for: trick.duration)
    }

    /// Trigger a spontaneous or requested interplay animation (play, cuddle, 2-leg dance, zoomies).
    func triggerPairPlay(_ requested: PairPlayKind? = nil, force: Bool = false) {
        let hasPair = appearance.visibleDogs.count > 1
        // A single dog sometimes plays on its own with a trick it knows instead of zoomies.
        if !hasPair, requested == nil, (force || canStartRandomPairPlay), Bool.random(),
           let trick = unlockedTricks.filter(\.isSoloPlay).randomElement() {
            if force {
                barkTask?.cancel()
                bubbleTask?.cancel()
                overlay = .none
            }
            react(trick.mood, for: trick.duration)
            return
        }
        let available = PairPlayKind.allCases.filter { !$0.requiresPair || hasPair }
        guard !available.isEmpty else { return }

        let chosen: PairPlayKind
        if let requested, available.contains(requested) {
            chosen = requested
        } else {
            let pool = available.count > 1 ? available.filter { $0 != lastPairPlayKind } : available
            chosen = pool.randomElement() ?? available[0]
        }

        if force {
            barkTask?.cancel()
            bubbleTask?.cancel()
            reactionTask?.cancel()
            reaction = nil
            overlay = .none
        } else {
            guard canStartRandomPairPlay else { return }
        }

        pairPlayTask?.cancel()
        lastPairPlayKind = chosen
        let event = PairPlayEvent(
            kind: chosen,
            startedAt: Date(),
            leaderIsLeft: Bool.random(),
            seed: Double.random(in: 0...1)
        )
        pairPlay = event
        let duration = chosen.duration
        pairPlayTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self else { return }
            if self.pairPlay?.id == event.id {
                self.pairPlay = nil
            }
            self.pairPlayTask = nil
        }
    }

    func cancelPairPlay() {
        pairPlayTask?.cancel()
        pairPlayTask = nil
        if pairPlay != nil { pairPlay = nil }
    }

    private var canStartRandomPairPlay: Bool {
        !animationsPaused
            && overlay == .none
            && tracker.walk == nil
            && reaction == nil
            && pairPlay == nil
            && !isLate
            && !isDoomscrolling
            && !signals.isOnCall
            && temperament != .mopey
    }

    private func scheduleNextPairPlay(initial: Bool = false) {
        pairPlayScheduler?.cancel()
        let delay = initial ? Double.random(in: 14...28) : Double.random(in: 38...95)
        pairPlayScheduler = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            if self.canStartRandomPairPlay {
                self.triggerPairPlay(nil, force: false)
            }
            self.scheduleNextPairPlay(initial: false)
        }
    }

    /// Ask the dogs right now for a time-aware goal, workout, or study action.
    func suggestGoalAction() {
        runGoalRedirect(padToThresholds: false)
    }

    /// Preview a time-aware goal redirect speech bubble immediately.
    func demoGoalRedirect() {
        runGoalRedirect(padToThresholds: true)
    }

    /// Runs the redirect pipeline on demand. The demo pads totals to the configured thresholds so it
    /// looks like a real nudge; an on-demand suggestion shows a time-of-day badge instead of counts.
    private func runGoalRedirect(padToThresholds: Bool) {
        let host = tracker.streakHost.flatMap { $0 == tracker.currentKey ? $0 : nil }
        let siteVisits = host.flatMap { tracker.today.siteVisits?[$0]?.count } ?? 0
        let siteSeconds = host.flatMap { tracker.today.sites[$0] } ?? 0
        var visits = tracker.today.distractingVisits(matching: Prefs.isDistracting)
        var seconds = tracker.today.distractingSeconds(matching: Prefs.isDistracting)
        if padToThresholds {
            visits = max(Prefs.distractionVisitInterval, visits)
            seconds = max(TimeInterval(Prefs.distractionMinuteInterval * 60), seconds)
        }
        let event = DistractionThresholdEvent(
            trigger: .visits,
            host: host,
            currentSiteVisits: siteVisits,
            currentSiteSeconds: siteSeconds,
            totalVisits: visits,
            totalSeconds: seconds,
            date: Date(),
            isDemo: true,
            showsDistractionCount: padToThresholds
        )
        redirectTask?.cancel()
        redirectTask = nil
        overlay = .none
        _ = handleDistractionThreshold(event)
    }

    @discardableResult
    private func handleDistractionThreshold(_ event: DistractionThresholdEvent) -> Bool {
        guard event.isDemo || tracker.walk == nil else { return false }
        guard event.isDemo || !signals.isOnCall else { return false }
        if !event.isDemo {
            guard overlay == .none, redirectTask == nil else { return false }
        }

        let expectedOverlay: Overlay
        if event.isDemo, Prefs.smartRedirectSuggestions, Prefs.apiKey != nil {
            let thinking = Overlay.bubble(Nudge(
                mood: .alert,
                action: "thinks of a good next step",
                text: "Looking over your goals and schedule…",
                hasTail: true,
                primary: ("Cancel", .dismiss)
            ))
            overlay = thinking
            expectedOverlay = thinking
        } else {
            expectedOverlay = .none
        }

        let plans = goalBook.plans
        let pinned = goalBook.next?.reference
        let transcripts = library.records
        let openTodos = dailyTodos.orderedItems.filter { !$0.done }.map(\.title)
        let syncedToday = calendarSync.events(on: event.date).map { "\($0.title) (\($0.timeLabel))" }
        let localToday = calendarEvents.events(on: event.date).map(\.title)
        let upcomingEvents = syncedToday + localToday
        let recent = recentRedirectKeys

        redirectTask = Task { [weak self] in
            let suggestion = await DistractionRedirectEngine.suggest(
                event: event,
                plans: plans,
                pinnedStep: pinned,
                transcripts: transcripts,
                openTodos: openTodos,
                upcomingEvents: upcomingEvents,
                recentKeys: recent
            )
            guard !Task.isCancelled, let self else { return }
            self.redirectTask = nil
            guard event.isDemo || self.tracker.walk == nil else { return }
            guard self.overlay == expectedOverlay else { return }

            self.recentRedirectKeys.removeAll { $0 == suggestion.candidateKey }
            self.recentRedirectKeys.insert(suggestion.candidateKey, at: 0)
            if self.recentRedirectKeys.count > 8 { self.recentRedirectKeys.removeLast() }

            if !event.isDemo { self.tracker.countNudge() }
            let primaryLabel = event.host != nil ? "Close tab & go" : "Go do it"
            let secondary: (String, NudgeAction) = event.isDemo ? ("Later", .dismiss) : ("Snooze 15m", .snooze(15))
            self.overlay = .bubble(Nudge(
                mood: suggestion.mood,
                action: suggestion.stageDirection,
                badge: event.summaryBadge,
                text: suggestion.message,
                link: suggestion.link,
                hasTail: true,
                primary: (primaryLabel, .openRedirect(suggestion.link, closeHost: event.host)),
                secondary: secondary
            ))
            self.autoDismiss(after: 45)
        }
        return true
    }

    // MARK: - Archivist

    func startPaste() {
        if !showingTranscriptImport {
            draft = nil
            organizeError = nil
            showingTranscriptImport = true
            if draftText.isEmpty, let clip = NSPasteboard.general.string(forType: .string), clip.count > 200 {
                draftText = clip
            }
        }
        overlay = .none
        openLibraryWindow?()
    }

    func cancelTranscriptImport() {
        organizeTask?.cancel()
        organizeTask = nil
        isOrganizing = false
        organizeError = nil
        draft = nil
        showingTranscriptImport = false
    }

    func editTranscriptDraft() {
        draft = nil
        organizeError = nil
    }

    func organize() {
        guard showingTranscriptImport, !isOrganizing else { return }
        guard !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            organizeError = "Paste some text first."
            return
        }
        let text = draftText
        isOrganizing = true
        organizeError = nil
        let source = draftSource
        let existing = library.categories
        organizeTask = Task { [weak self] in
            do {
                let record = try await Archivist.organize(text: text, sourceHint: source, existing: existing)
                guard !Task.isCancelled, let self else { return }
                draft = TranscriptDraft(record)
                isOrganizing = false
                organizeTask = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                isOrganizing = false
                organizeError = error.localizedDescription
                organizeTask = nil
            }
        }
    }

    func fileDraft(_ draft: TranscriptDraft) {
        guard showingTranscriptImport, self.draft === draft else { return }
        var record = draft.record
        record.title = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !record.title.isEmpty else { organizeError = "Give this transcript a title."; return }
        record.prepareFiling()
        guard let id = library.insert(record) else {
            organizeError = "Doggo couldn’t save the transcript. Try again."
            return
        }
        cancelTranscriptImport()
        draftText = ""
        draftSource = ""
        filedTranscriptID = id
        react(.wag, for: 3)
    }
}
