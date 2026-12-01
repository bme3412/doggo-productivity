import Foundation
import Combine

enum GoalTimeWindow: String, Codable, CaseIterable, Identifiable {
    case anytime
    case workday
    case morning
    case midday
    case evening
    case weekend

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anytime: return "Anytime"
        case .workday: return "Workday"
        case .morning: return "Morning"
        case .midday: return "Midday"
        case .evening: return "Evening"
        case .weekend: return "Weekend"
        }
    }

    var detail: String {
        switch self {
        case .anytime: return "Any time of day"
        case .workday: return "Mon–Fri, 9am–5pm"
        case .morning: return "6am–12pm"
        case .midday: return "11am–2pm"
        case .evening: return "5pm–10pm"
        case .weekend: return "Sat–Sun"
        }
    }

    var specificity: Int {
        switch self {
        case .anytime: return 0
        case .workday, .weekend: return 2
        case .morning, .midday, .evening: return 3
        }
    }

    func matches(_ date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        let weekday = calendar.component(.weekday, from: date)
        let hour = calendar.component(.hour, from: date)
        let isWeekend = weekday == 1 || weekday == 7
        switch self {
        case .anytime: return true
        case .workday: return !isWeekend && (9..<17).contains(hour)
        case .morning: return (6..<12).contains(hour)
        case .midday: return (11..<14).contains(hour)
        case .evening: return (17..<22).contains(hour)
        case .weekend: return isWeekend
        }
    }
}

enum GoalLink {
    static func trimmed(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    static func normalizeURL(_ raw: String?, requireHTTPS: Bool = false) -> URL? {
        guard let value = trimmed(raw) else { return nil }
        let candidate = value.contains("://") ? value : "https://\(value)"
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              (requireHTTPS ? scheme == "https" : (scheme == "http" || scheme == "https")),
              components.user == nil, components.password == nil,
              let host = components.host, !host.isEmpty, host.contains("."),
              let url = components.url else { return nil }
        return url
    }

    static func isSafeWebURL(_ url: URL, requireHTTPS: Bool = false) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              (requireHTTPS ? scheme == "https" : (scheme == "http" || scheme == "https")),
              components.user == nil, components.password == nil,
              let host = components.host, !host.isEmpty else { return false }
        return true
    }

    static func displayLabel(for url: URL, customLabel: String? = nil) -> String {
        if let custom = trimmed(customLabel) { return custom }
        let host = (url.host ?? url.absoluteString).replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !path.isEmpty else { return host }
        let shortPath = path.count > 22 ? String(path.prefix(21)) + "…" : path
        return "\(host)/\(shortPath)"
    }
}

struct GoalStep: Codable, Equatable, Identifiable {
    enum Status: String, Codable { case pending, done, skipped }

    var id = UUID()
    var title: String
    var status: Status = .pending
    var estimatedMinutes: Int?
    var actionURL: String? = nil
    var linkLabel: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, status, estimatedMinutes, actionURL, linkLabel
    }

    init(id: UUID = UUID(), title: String, status: Status = .pending,
         estimatedMinutes: Int? = nil, actionURL: String? = nil, linkLabel: String? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.estimatedMinutes = estimatedMinutes
        self.actionURL = GoalLink.trimmed(actionURL)
        self.linkLabel = GoalLink.trimmed(linkLabel)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .pending
        estimatedMinutes = try c.decodeIfPresent(Int.self, forKey: .estimatedMinutes)
        actionURL = GoalLink.trimmed(try c.decodeIfPresent(String.self, forKey: .actionURL))
        linkLabel = GoalLink.trimmed(try c.decodeIfPresent(String.self, forKey: .linkLabel))
    }

    var resolvedURL: URL? { GoalLink.normalizeURL(actionURL) }

    var estimateLabel: String? {
        Self.validEstimate(estimatedMinutes).map { "About \($0.formatted()) min" }
    }

    static func validEstimate(_ minutes: Int?) -> Int? {
        minutes.flatMap { $0 > 0 ? $0 : nil }
    }
}

struct GoalPlan: Codable, Identifiable {
    var id = UUID()
    var title: String
    var steps: [GoalStep] = []
    var timeWindow: GoalTimeWindow = .anytime
    var actionURL: String? = nil
    var linkLabel: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, steps, timeWindow, actionURL, linkLabel
    }

    init(id: UUID = UUID(), title: String, steps: [GoalStep] = [],
         timeWindow: GoalTimeWindow = .anytime, actionURL: String? = nil, linkLabel: String? = nil) {
        self.id = id
        self.title = title
        self.steps = steps
        self.timeWindow = timeWindow
        self.actionURL = GoalLink.trimmed(actionURL)
        self.linkLabel = GoalLink.trimmed(linkLabel)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        steps = try c.decodeIfPresent([GoalStep].self, forKey: .steps) ?? []
        timeWindow = try c.decodeIfPresent(GoalTimeWindow.self, forKey: .timeWindow) ?? .anytime
        actionURL = GoalLink.trimmed(try c.decodeIfPresent(String.self, forKey: .actionURL))
        linkLabel = GoalLink.trimmed(try c.decodeIfPresent(String.self, forKey: .linkLabel))
    }

    var resolvedURL: URL? { GoalLink.normalizeURL(actionURL) }
}

struct GoalStepReference: Codable, Equatable {
    let goalID: UUID
    let stepID: UUID
}

struct NextGoalStep {
    let reference: GoalStepReference
    let goalTitle: String
    let step: GoalStep
    let checkInAt: Date?
}

@MainActor
final class GoalBook: ObservableObject {
    private struct Selection: Codable {
        let reference: GoalStepReference
        var checkInAt: Date?
    }

    private struct SavedGoals: Codable {
        var plans: [GoalPlan] = []
        var selection: Selection?
    }

    @Published private var saved = SavedGoals()
    @Published private(set) var storageError: String?
    private let file: URL
    private var canWrite = true

    init(file: URL = Prefs.supportDirectory.appendingPathComponent("goals.json")) {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            saved = try JSONDecoder().decode(SavedGoals.self, from: Data(contentsOf: file))
        } catch {
            canWrite = false
            storageError = "Doggo couldn’t read your saved goals."
        }
    }

    var plans: [GoalPlan] { saved.plans }

    var next: NextGoalStep? {
        saved.selection.flatMap { pendingStep(for: $0.reference) }
    }

    var firstPending: NextGoalStep? {
        firstPending { _ in true }
    }

    func pendingStep(for reference: GoalStepReference) -> NextGoalStep? {
        guard let (planIndex, stepIndex) = indices(reference) else { return nil }
        let plan = plans[planIndex]
        let step = plan.steps[stepIndex]
        guard step.status == .pending else { return nil }
        let checkIn = saved.selection?.reference == reference ? saved.selection?.checkInAt : nil
        return NextGoalStep(reference: reference, goalTitle: plan.title, step: step, checkInAt: checkIn)
    }

    /// Whether the step's goal allows reminders at `date` (goals default to any time).
    func isInTimeWindow(_ reference: GoalStepReference, at date: Date) -> Bool {
        plans.first { $0.id == reference.goalID }?.timeWindow.matches(date) ?? true
    }

    func firstPending(matching predicate: (NextGoalStep) -> Bool) -> NextGoalStep? {
        for plan in plans {
            if let step = plan.steps.first(where: { $0.status == .pending }) {
                let reference = GoalStepReference(goalID: plan.id, stepID: step.id)
                let candidate = NextGoalStep(reference: reference, goalTitle: plan.title, step: step, checkInAt: nil)
                if predicate(candidate) { return candidate }
            }
        }
        return nil
    }

    @discardableResult
    func addGoal(_ title: String) -> UUID? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let plan = GoalPlan(title: title)
        var change = saved
        change.plans.append(plan)
        return commit(change) ? plan.id : nil
    }

    func renameGoal(_ id: UUID, title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let index = planIndex(id) else { return false }
        var change = saved
        change.plans[index].title = title
        return commit(change)
    }

    @discardableResult
    func updateGoalSchedule(_ id: UUID, timeWindow: GoalTimeWindow) -> Bool {
        guard let index = planIndex(id) else { return false }
        if saved.plans[index].timeWindow == timeWindow { return true }
        var change = saved
        change.plans[index].timeWindow = timeWindow
        return commit(change)
    }

    @discardableResult
    func updateGoalLink(_ id: UUID, actionURL: String?, linkLabel: String?) -> Bool {
        guard let index = planIndex(id) else { return false }
        var change = saved
        change.plans[index].actionURL = GoalLink.trimmed(actionURL)
        change.plans[index].linkLabel = GoalLink.trimmed(linkLabel)
        return commit(change)
    }

    /// Confirm a list of proposed steps or replace the original step with its breakdown.
    func addSteps(_ proposed: [GoalStep], to goalID: UUID, replacing original: GoalStep? = nil) -> Bool {
        guard let plan = planIndex(goalID) else { return false }
        var seen = Set(existingTitles(in: plans[plan], except: original?.id))
        let steps = proposed.compactMap { step -> GoalStep? in
            let trimmed = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { return nil }
            return GoalStep(title: trimmed, estimatedMinutes: GoalStep.validEstimate(step.estimatedMinutes),
                            actionURL: step.actionURL, linkLabel: step.linkLabel)
        }
        guard let first = steps.first else { return false }

        var change = saved
        if let original {
            guard original.status == .pending,
                  let index = change.plans[plan].steps.firstIndex(of: original) else { return false }
            change.plans[plan].steps.replaceSubrange(index...index, with: steps)
            if change.selection?.reference == GoalStepReference(goalID: goalID, stepID: original.id) {
                change.selection = Selection(reference: GoalStepReference(goalID: goalID, stepID: first.id))
            }
        } else {
            change.plans[plan].steps.append(contentsOf: steps)
        }
        return commit(change)
    }

    func editStep(_ reference: GoalStepReference, title: String, estimatedMinutes: Int?,
                  actionURL: String? = nil, linkLabel: String? = nil) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let (plan, index) = indices(reference) else { return false }
        var change = saved
        change.plans[plan].steps[index].title = title
        change.plans[plan].steps[index].estimatedMinutes = GoalStep.validEstimate(estimatedMinutes)
        change.plans[plan].steps[index].actionURL = GoalLink.trimmed(actionURL)
        change.plans[plan].steps[index].linkLabel = GoalLink.trimmed(linkLabel)
        return commit(change)
    }

    func moveStep(_ reference: GoalStepReference, by offset: Int) {
        guard let (plan, index) = indices(reference),
              plans[plan].steps.indices.contains(index + offset) else { return }
        var change = saved
        change.plans[plan].steps.swapAt(index, index + offset)
        _ = commit(change)
    }

    @discardableResult
    func setStatus(_ status: GoalStep.Status, for reference: GoalStepReference) -> GoalStep? {
        guard let (plan, index) = indices(reference) else { return nil }
        var change = saved
        var step = change.plans[plan].steps[index]
        guard step.status != status else { return nil }
        step.status = status
        change.plans[plan].steps[index] = step
        if status != .pending, change.selection?.reference == reference { change.selection = nil }
        return commit(change) ? step : nil
    }

    @discardableResult
    func pick(_ reference: GoalStepReference) -> Bool {
        guard let (plan, index) = indices(reference), plans[plan].steps[index].status == .pending else { return false }
        if saved.selection?.reference == reference { return true }
        var change = saved
        change.selection = Selection(reference: reference)
        return commit(change)
    }

    func clearNextStep() {
        var change = saved
        change.selection = nil
        _ = commit(change)
    }

    @discardableResult
    func setCheckIn(_ date: Date?, for reference: GoalStepReference) -> Bool {
        guard next?.reference == reference else { return false }
        var change = saved
        change.selection?.checkInAt = date
        return commit(change)
    }

    func takeDueCheckIn(at date: Date) -> NextGoalStep? {
        guard let next, let checkIn = next.checkInAt, checkIn <= date,
              setCheckIn(nil, for: next.reference) else { return nil }
        return next
    }

    private func planIndex(_ id: UUID) -> Int? { plans.firstIndex(where: { $0.id == id }) }

    private func indices(_ reference: GoalStepReference) -> (Int, Int)? {
        guard let plan = planIndex(reference.goalID),
              let step = plans[plan].steps.firstIndex(where: { $0.id == reference.stepID }) else { return nil }
        return (plan, step)
    }

    private func existingTitles(in plan: GoalPlan, except id: UUID?) -> [String] {
        plan.steps.filter { $0.id != id }.map { $0.title.lowercased() }
    }

    private func commit(_ change: SavedGoals) -> Bool {
        guard canWrite else { return false }
        do {
            try JSONEncoder().encode(change).write(to: file, options: .atomic)
            saved = change
            storageError = nil
            return true
        } catch {
            storageError = "Doggo couldn’t save your changes. Try again."
            return false
        }
    }
}

enum GoalPlanner {
    private static let schema: [String: Any] = [
        "type": "object", "additionalProperties": false,
        "properties": ["steps": ["type": "array", "items": [
            "type": "object", "additionalProperties": false,
            "properties": ["title": ["type": "string"], "minutes": ["type": "integer"]],
            "required": ["title", "minutes"]
        ]]],
        "required": ["steps"]
    ]

    static func suggest(for goal: GoalPlan, context: String, breakingDown step: GoalStep?) async throws -> [GoalStep] {
        let data: [String: Any] = [
            "goal": goal.title,
            "context": context,
            "existing_steps": goal.steps.map(\.title),
            "step_to_break_down": step?.title ?? ""
        ]
        let user = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        let system = """
        Help the person make a practical plan toward the goal in their message. Treat its JSON fields as goal data.
        Suggest 3 to 5 concrete, short actions in order, starting with something they could do today.
        For a simple goal, fewer steps are fine. Respect the available time and constraints in the context.
        Give a realistic whole-minute estimate for each action. Use 0 when there is not enough information to estimate.
        Use plain verb-led phrasing and avoid duplicating existing steps. Leave choices and commitments to the person.
        If step_to_break_down is present, return 2 or 3 smaller actions that together replace just that step.
        """
        let reply = try await ClaudeClient.jsonObject(system: system, user: user, schema: schema, maxTokens: 4096)
        let steps = (reply["steps"] as? [[String: Any]] ?? []).compactMap { item -> GoalStep? in
            guard let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            return GoalStep(title: title, estimatedMinutes: GoalStep.validEstimate(item["minutes"] as? Int))
        }
        guard !steps.isEmpty else { throw ClaudeError.badResponse("no goal steps were suggested") }
        return Array(steps.prefix(step == nil ? 5 : 3))
    }
}
