import Foundation

struct UsageProgress: Codable {
    static let milestones = [10, 50, 100]
    var counted: Set<String> = []
    var reached: Set<Int> = []
    var seenDays: Set<String> = []
    var requestedVersions: Set<String> = []

    mutating func recordExport(key: String) -> Int? {
        guard counted.insert(key).inserted else { return nil }
        let total = counted.count
        guard Self.milestones.contains(total), reached.insert(total).inserted else { return nil }
        return total
    }

    mutating func recordUse(on date: Date = .now, calendar: Calendar = .current) {
        let day = calendar.dateComponents([.era, .year, .month, .day], from: date)
        seenDays.insert("\(day.era ?? 0)-\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)")
    }

    func canRequest(version: String) -> Bool {
        seenDays.count >= 3 && counted.count >= 5 && !requestedVersions.contains(version)
    }

    mutating func markRequested(version: String) { requestedVersions.insert(version) }
}
