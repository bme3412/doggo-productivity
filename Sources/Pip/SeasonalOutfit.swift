import Foundation

/// A hat the dogs wear at certain times of year.
enum SeasonalOutfit: Equatable, CaseIterable {
    case santaHat, partyHat, witchHat, heartBoppers, shamrockHat, birthdayHat

    /// The hat for `date`. The anniversary of the day you first met the dogs wins over every holiday.
    static func current(on date: Date, metOn firstDay: Date? = nil,
                        calendar: Calendar = .autoupdatingCurrent) -> SeasonalOutfit? {
        if let firstDay, yearsTogether(on: date, metOn: firstDay, calendar: calendar) != nil { return .birthdayHat }
        let parts = calendar.dateComponents([.month, .day], from: date)
        switch (parts.month, parts.day) {
        case (12, _): return .santaHat
        case (1, 1): return .partyHat
        case (2, 14): return .heartBoppers
        case (3, 17): return .shamrockHat
        case (10, let day?) where day >= 25: return .witchHat
        default: return nil
        }
    }

    /// Whole years since `firstDay` when `date` is its anniversary, otherwise nil.
    /// Someone who met the dogs on February 29 celebrates on February 28 in other years.
    static func yearsTogether(on date: Date, metOn firstDay: Date,
                              calendar: Calendar = .autoupdatingCurrent) -> Int? {
        let met = calendar.dateComponents([.year, .month, .day], from: firstDay)
        let now = calendar.dateComponents([.year, .month, .day], from: date)
        guard let metYear = met.year, let year = now.year, year > metYear,
              let month = met.month, var day = met.day else { return nil }
        if month == 2, day == 29,
           let feb = calendar.date(from: DateComponents(year: year, month: 2)),
           calendar.range(of: .day, in: .month, for: feb)?.count == 28 {
            day = 28
        }
        guard now.month == month, now.day == day else { return nil }
        return year - metYear
    }
}
