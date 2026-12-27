import Foundation

/// Archive the logical attachment ID. Restoring creates a new private file.
struct WorkspacePhoto: Codable, Equatable, Sendable {
    let id: UUID
    let profile: UUID
    let bytes: Data
}

enum ModuleRecord: Codable, Equatable, Sendable {
    case pay(PayEvent)
    case workspace(WorkspaceEvent)
    case photo(WorkspacePhoto)

    var profile: UUID {
        switch self {
        case .pay(let event): event.profile
        case .workspace(let event): event.profile
        case .photo(let photo): photo.profile
        }
    }
}
