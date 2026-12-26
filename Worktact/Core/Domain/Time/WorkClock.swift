import Foundation

/// Read once per operation so all decisions use the same instant.
protocol WorkClock: Sendable {
    func now() -> Date
}

struct SystemWorkClock: WorkClock {
    func now() -> Date { Date() }
}
