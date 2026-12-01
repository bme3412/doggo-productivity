import Foundation

/// A hat the dogs wear at certain times of year.
enum SeasonalOutfit: Equatable {
    case santaHat, partyHat, witchHat

    static func current(on date: Date, calendar: Calendar = .autoupdatingCurrent) -> SeasonalOutfit? {
        let parts = calendar.dateComponents([.month, .day], from: date)
        switch (parts.month, parts.day) {
        case (12, _): return .santaHat
        case (1, 1): return .partyHat
        case (10, let day?) where day >= 25: return .witchHat
        default: return nil
        }
    }
}
