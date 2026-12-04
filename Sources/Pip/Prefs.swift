import Foundation
import Security

/// Strictness levels for the Warden, expressed as dog behaviour.
enum Strictness: Int, CaseIterable, Identifiable {
    case nap = 0, sigh, fetch, bark
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .nap: return "Nap"
        case .sigh: return "Sigh"
        case .fetch: return "Fetch"
        case .bark: return "Bark"
        }
    }
    var explanation: String {
        explanation(sigh: Prefs.sighMinutes, fetch: Prefs.fetchMinutes, bark: Prefs.barkMinutes)
    }

    func explanation(sigh: Int, fetch: Int, bark: Int) -> String {
        let clampedSigh = max(1, sigh)
        let clampedFetch = max(fetch, clampedSigh)
        let clampedBark = max(bark, clampedFetch)
        switch self {
        case .nap: return "Tracks screen time quietly."
        case .sigh: return "Sighs after \(clampedSigh) min on a distracting site."
        case .fetch: return "Sighs at \(clampedSigh)m and asks to play fetch at \(clampedFetch)m."
        case .bark: return "Sighs at \(clampedSigh)m, asks to play fetch at \(clampedFetch)m, and gives a tab-close warning at \(clampedBark)m."
        }
    }
}

/// Thin wrapper over UserDefaults so every setting lives in one place.
enum Prefs {
    static let d = UserDefaults.standard

    static let defaultClaudeModel = "claude-sonnet-5-5"

    static func registerDefaults() {
        d.register(defaults: [
            "level": Strictness.fetch.rawValue,
            "coachReminders": true,
            "roamEnabled": true,
            "seasonalOutfits": true,
            "dogSounds": false,
            "calendarAssistant": true,
            "sighMinutes": 15,
            "fetchMinutes": 20,
            "barkMinutes": 30,
            "distractionRedirectsEnabled": true,
            "distractionVisitInterval": 3,
            "distractionMinuteInterval": 15,
            "distractionCooldownMinutes": 5,
            "smartRedirectSuggestions": false,
            "sharePersonalContextInRedirects": false,
            "minutesPerMile": 10.0,
            "claudeModel": defaultClaudeModel,
            "distracting": [
                "reddit.com", "x.com", "twitter.com", "youtube.com", "facebook.com",
                "instagram.com", "tiktok.com", "news.ycombinator.com"
            ]
        ])
    }

    static var level: Strictness {
        get { Strictness(rawValue: d.integer(forKey: "level")) ?? .fetch }
        set { d.set(newValue.rawValue, forKey: "level") }
    }
    static var seasonalOutfits: Bool {
        get { d.bool(forKey: "seasonalOutfits") }
        set { d.set(newValue, forKey: "seasonalOutfits") }
    }

    static var dogSounds: Bool {
        get { d.bool(forKey: "dogSounds") }
        set { d.set(newValue, forKey: "dogSounds") }
    }

    static var roamEnabled: Bool {
        get { d.bool(forKey: "roamEnabled") }
        set { d.set(newValue, forKey: "roamEnabled") }
    }

    static var coachReminders: Bool {
        get { d.bool(forKey: "coachReminders") }
        set { d.set(newValue, forKey: "coachReminders") }
    }
    static var calendarAssistant: Bool {
        get { d.bool(forKey: "calendarAssistant") }
        set { d.set(newValue, forKey: "calendarAssistant") }
    }
    static var sighMinutes: Int {
        get { max(1, d.integer(forKey: "sighMinutes")) }
        set { d.set(newValue, forKey: "sighMinutes") }
    }
    static var fetchMinutes: Int {
        get { max(1, d.integer(forKey: "fetchMinutes")) }
        set { d.set(newValue, forKey: "fetchMinutes") }
    }
    static var barkMinutes: Int {
        get { max(1, d.integer(forKey: "barkMinutes")) }
        set { d.set(newValue, forKey: "barkMinutes") }
    }
    static var distractionRedirectsEnabled: Bool {
        get { d.bool(forKey: "distractionRedirectsEnabled") }
        set { d.set(newValue, forKey: "distractionRedirectsEnabled") }
    }
    static var distractionVisitInterval: Int {
        get { max(1, d.integer(forKey: "distractionVisitInterval")) }
        set { d.set(max(1, newValue), forKey: "distractionVisitInterval") }
    }
    static var distractionMinuteInterval: Int {
        get { max(1, d.integer(forKey: "distractionMinuteInterval")) }
        set { d.set(max(1, newValue), forKey: "distractionMinuteInterval") }
    }
    static var distractionCooldownMinutes: Int {
        get { max(1, d.integer(forKey: "distractionCooldownMinutes")) }
        set { d.set(max(1, newValue), forKey: "distractionCooldownMinutes") }
    }
    static var smartRedirectSuggestions: Bool {
        get { d.bool(forKey: "smartRedirectSuggestions") }
        set { d.set(newValue, forKey: "smartRedirectSuggestions") }
    }
    static var sharePersonalContextInRedirects: Bool {
        get { d.bool(forKey: "sharePersonalContextInRedirects") }
        set { d.set(newValue, forKey: "sharePersonalContextInRedirects") }
    }
    static var minutesPerMile: Double {
        get { max(4, d.double(forKey: "minutesPerMile")) }
        set { d.set(newValue, forKey: "minutesPerMile") }
    }
    static var claudeModel: String {
        get {
            let saved = d.string(forKey: "claudeModel")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return saved.isEmpty ? defaultClaudeModel : saved
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            d.set(trimmed.isEmpty ? defaultClaudeModel : trimmed, forKey: "claudeModel")
        }
    }
    static var distractingDomains: [String] {
        get { d.stringArray(forKey: "distracting") ?? [] }
        set { d.set(newValue, forKey: "distracting") }
    }

    static func isDistracting(_ host: String) -> Bool {
        distractingDomains.contains { entry in
            let value = entry.lowercased()
            let domain = value.hasPrefix("www.") ? String(value.dropFirst(4)) : value
            return host == domain || host.hasSuffix("." + domain)
        }
    }

    static var focusGoals: [FocusGoal] {
        get {
            guard let data = d.data(forKey: "focusGoals") else { return [] }
            return (try? JSONDecoder().decode([FocusGoal].self, from: data)) ?? []
        }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "focusGoals") }
    }

    static var goalReminders: GoalReminderSchedule {
        get {
            guard let data = d.data(forKey: "goalReminders"),
                  let schedule = try? JSONDecoder().decode(GoalReminderSchedule.self, from: data) else { return .init() }
            return schedule
        }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "goalReminders") }
    }

    static var lastGoalReminderDay: String? {
        get { d.string(forKey: "lastGoalReminderDay") }
        set { d.set(newValue, forKey: "lastGoalReminderDay") }
    }

    static var walkDuration: TimeInterval? {
        get { d.object(forKey: "walkDuration") as? TimeInterval }
        set { d.set(newValue, forKey: "walkDuration") }
    }

    static var walkStart: Date? {
        get { d.object(forKey: "walkStart") as? Date }
        set { d.set(newValue, forKey: "walkStart") }
    }

    static var bestFocusStreak: Int {
        get { d.integer(forKey: "bestFocusStreak") }
        set { d.set(newValue, forKey: "bestFocusStreak") }
    }

    static var accessory: Accessory {
        get { Accessory(rawValue: d.string(forKey: "accessory") ?? "") ?? .classic }
        set { d.set(newValue.rawValue, forKey: "accessory") }
    }

    static var lastGreetingDay: String? {
        get { d.string(forKey: "lastGreetingDay") }
        set { d.set(newValue, forKey: "lastGreetingDay") }
    }

    /// The day you first met the dogs ("yyyy-MM-dd"), for their anniversary.
    static var firstDay: String? {
        get { d.string(forKey: "firstDay") }
        set { d.set(newValue, forKey: "firstDay") }
    }

    static var lastAnniversaryDay: String? {
        get { d.string(forKey: "lastAnniversaryDay") }
        set { d.set(newValue, forKey: "lastAnniversaryDay") }
    }

    static var lastBedtimeEvening: String? {
        get { d.string(forKey: "lastBedtimeEvening") }
        set { d.set(newValue, forKey: "lastBedtimeEvening") }
    }

    static var lastReportWeek: String? {
        get { d.string(forKey: "lastReportWeek") }
        set { d.set(newValue, forKey: "lastReportWeek") }
    }

    static var lastMorningBriefDay: String? {
        get { d.string(forKey: "lastMorningBriefDay") }
        set { d.set(newValue, forKey: "lastMorningBriefDay") }
    }

    static var dogOrigin: NSPoint? {
        get {
            guard d.object(forKey: "dogOriginX") != nil,
                  d.object(forKey: "dogOriginY") != nil else { return nil }
            return NSPoint(x: d.double(forKey: "dogOriginX"), y: d.double(forKey: "dogOriginY"))
        }
        set {
            if let point = newValue {
                d.set(point.x, forKey: "dogOriginX")
                d.set(point.y, forKey: "dogOriginY")
            } else {
                d.removeObject(forKey: "dogOriginX")
                d.removeObject(forKey: "dogOriginY")
            }
        }
    }

    /// API key: Keychain first, then the ANTHROPIC_API_KEY environment variable.
    static var hasKeychainAPIKey: Bool {
        if let k = Keychain.get(account: "anthropic"), !k.isEmpty { return true }
        return false
    }

    static var hasEnvironmentAPIKey: Bool {
        if let k = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !k.isEmpty { return true }
        return false
    }

    static var apiKey: String? {
        if let k = Keychain.get(account: "anthropic"), !k.isEmpty { return k }
        if let k = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !k.isEmpty { return k }
        return nil
    }

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Share the existing library and activity history across the app rename.
        let dir = base.appendingPathComponent("Pip", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

enum Keychain {
    static let service = "com.brendan.pip"

    @discardableResult
    static func set(_ value: String, account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let deleteStatus = SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else {
            return deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound
        }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
