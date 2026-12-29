import Foundation

/// Tracks only temporary IDs returned to a nested form editor. An attachment
/// adopted by the outer draft survives cancellation of the next edit.
@MainActor
final class DraftPhotoSelections {
    private var adopted = Set<UUID>()
    private var choices = [UUID: UUID]()
    private(set) var interval = UUID()

    /// A replacement inside this sheet can retire its own previous selection,
    /// never the value that the parent needs if this sheet is cancelled.
    func selected(_ id: UUID, field: UUID) -> Set<UUID> {
        let previous = choices.updateValue(id, forKey: field)
        guard let previous, !adopted.contains(previous), !choices.values.contains(previous) else { return [] }
        return [previous]
    }

    /// Only run at an explicit nested dismissal or an outer removal. A camera
    /// or photo picker covering the current view does not end the interval.
    func finish(keeping referenced: Set<UUID>) -> Set<UUID> {
        interval = UUID()
        let owned = adopted.union(choices.values)
        choices.removeAll()
        adopted = owned.intersection(referenced)
        return owned.subtracting(adopted)
    }
}
