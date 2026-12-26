import Foundation

struct TrackingResult: Sendable {
    let state: FoundationState
    let snapshot: TrackingSnapshot
}

protocol TrackingRepository: Sendable {
    func refreshTracking() async throws -> TrackingResult
    func perform(_ command: TrackingCommand, revision: Int) async throws -> TrackingResult
    func page(for profiles: Set<UUID>, range: WorkInterval) async throws -> TrackingPage
    func editor(for profile: UUID) async throws -> EditorSource
    func preview(_ edit: ScheduleEdit, policy: TrackingPolicy) async throws -> ScheduleProposal
    func history(for profile: UUID, range: WorkInterval) async throws -> HistoryPreview
}
