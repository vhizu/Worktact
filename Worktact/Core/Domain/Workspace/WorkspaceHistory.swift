import Foundation

enum WorkspaceRunGroup: Hashable, Sendable { case all, active, completed }

struct WorkspaceHistoryPosition: Hashable, Sendable {
    enum Boundary: Hashable, Sendable {
        case shift(start: Date, id: UUID)
        case filterShift(start: Date, id: UUID)
        case run(WorkspaceRunGroup, created: Date, target: String)
    }

    let profile: UUID
    let generation: Int
    let boundary: Boundary
}

struct WorkspaceHistoryPage<Element: Sendable>: Sendable {
    let profile: UUID
    let generation: Int
    let rows: [Element]
    let next: WorkspaceHistoryPosition?
}

/// Read-only capability exposed to both the active and archived presenters.
protocol WorkspaceHistory: Sendable {
    func filterShiftPage(_ owner: UUID, generation: Int,
                         after cursor: WorkspaceHistoryPosition?) async throws -> WorkspaceHistoryPage<WorkspaceShift>
    func shiftPage(_ owner: UUID, generation: Int,
                   after cursor: WorkspaceHistoryPosition?) async throws -> WorkspaceHistoryPage<WorkspaceShift>
    func shiftChoice(_ owner: UUID, generation: Int, id: UUID) async throws -> WorkspaceShift
    func runPage(_ owner: UUID, generation: Int, group: WorkspaceRunGroup,
                 after cursor: WorkspaceHistoryPosition?) async throws -> WorkspaceHistoryPage<ChecklistRun>
}

extension WorkspaceSnapshot {
    /// Keep one extra, verified history selection with the frozen sheet. Never
    /// coalesce an unrelated profile or change the sheet's read generation.
    func including(shift: WorkspaceShift? = nil, run: ChecklistRun? = nil,
                   replacingFilterChoice: Bool = false) throws -> WorkspaceSnapshot {
        var choices = shifts
        var instances = runs
        if let shift {
            guard shift.profile == profile else { throw JournalIssue.wrongProfile }
            if let index = choices.firstIndex(where: { $0.id == shift.id }) {
                if replacingFilterChoice { choices[index] = shift }
            } else {
                choices.append(shift)
            }
        }
        if let run {
            guard run.version.profile == profile else { throw JournalIssue.wrongProfile }
            if let existing = runs.first(where: { $0.id == run.id }) {
                guard existing == run else { throw JournalIssue.stale }
            } else {
                instances.append(run)
            }
        }
        if choices == shifts && instances.count == runs.count { return self }
        return try WorkspaceSnapshot(profile: profile, profileName: profileName, zone: zone, generation: generation,
                                     shifts: choices, suggestedShift: suggestedShift, catalog: catalog, forms: forms,
                                     checklists: checklists, runs: instances, reminders: reminders, archived: archived,
                                     formHistory: formHistory, checklistHistory: checklistHistory)
    }
}
