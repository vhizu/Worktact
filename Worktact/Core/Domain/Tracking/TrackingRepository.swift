import Foundation

struct BackupReport: Equatable, Sendable {
    let state: FoundationState
    let tracking: TrackingCounts
}

struct TrackingCounts: Equatable, Sendable {
    var policies = 0
    var types = 0
    var rules = 0
    var exceptions = 0
    var shifts = 0
    var breaks = 0
    var events = 0
    var payDecisions = 0
    var workspaceRevisions = 0
    var photos = 0
}

struct TrackingResult: Sendable {
    let state: FoundationState
    let snapshot: TrackingSnapshot
    var checklistDeadline: Date?
    var checklistIssue = false
    var checklistClockWarning = false
    /// Present only on the result of a newly committed, live manual start.
    /// Refresh, import and command replay must never reinstate this signal.
    var startedShift: UUID?
}

protocol TrackingRepository: Sendable {
    func refreshTracking() async throws -> TrackingResult
    func perform(_ command: TrackingCommand, revision: Int) async throws -> TrackingResult
    func page(for profiles: Set<UUID>, range: WorkInterval) async throws -> TrackingPage
    func statistics(profile: UUID, first: LocalDay, last: LocalDay, night: NightBand?) async throws -> PeriodReport
    func editor(for profile: UUID) async throws -> EditorSource
    func preview(_ edit: ScheduleEdit, policy: TrackingPolicy) async throws -> ScheduleProposal
    func history(for profile: UUID, range: WorkInterval) async throws -> HistoryPreview
}
