import Foundation

/// Tricks the dogs perform on request. Some are learned by keeping up a focus streak.
enum DogTrick: String, CaseIterable, Identifiable {
    case shake, spin, playBow, beg, dance, rollOver, playDead

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shake: return "Shake"
        case .spin: return "Spin"
        case .playBow: return "Play bow"
        case .beg: return "Beg"
        case .dance: return "Dance"
        case .rollOver: return "Roll over"
        case .playDead: return "Play dead"
        }
    }

    var mood: Mood {
        switch self {
        case .shake: return .highFive
        case .spin: return .spin
        case .playBow: return .playBow
        case .beg: return .beg
        case .dance: return .dance
        case .rollOver: return .rollOver
        case .playDead: return .playDead
        }
    }

    var duration: TimeInterval {
        switch self {
        case .shake: return 2.5
        case .spin: return 2.4
        case .playBow: return 3
        case .beg: return 3
        case .dance: return 5
        case .rollOver: return 2.8
        case .playDead: return 4
        }
    }

    /// Focus days in a row needed to learn the trick (accessories unlock at 7 and 14).
    var requiredStreak: Int {
        switch self {
        case .shake, .spin, .playBow, .beg: return 0
        case .dance: return 3
        case .rollOver: return 5
        case .playDead: return 10
        }
    }

    /// Tricks a single dog may do on its own as spontaneous play.
    var isSoloPlay: Bool { self == .spin || self == .playBow || self == .dance }

    static func unlocked(bestStreak: Int) -> [DogTrick] {
        allCases.filter { $0.requiredStreak <= bestStreak }
    }

    /// The tricks newly learned when the best streak rises from `previous` to `current`.
    static func learned(from previous: Int, to current: Int) -> [DogTrick] {
        allCases.filter { $0.requiredStreak > previous && $0.requiredStreak <= current }
    }
}
