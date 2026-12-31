import Foundation

/// Only the app process uses its private temporary container. Swift initializes
/// 'shared' once, before any draft can be created. Reopening a repository or
/// another scene must never sweep an export that a picker is still using.
struct TemporaryFiles: Sendable {
    static let shared = TemporaryFiles(root: .temporaryDirectory)

    enum Purpose: String, CaseIterable, Sendable {
        case journal = "Journal-"
        case archive = "Worktact-Buffer-"
        case preview = "Worktact-Preview-"
    }

    private let root: URL

    init(root: URL) {
        self.root = root
        // A previous process can have stopped before its defer or deinit.
        // Never infer ownership of an arbitrary UUID, SQLite file or folder.
        let manager = FileManager.default
        guard Self.isDirectory(root),
              let entries = try? manager.contentsOfDirectory(atPath: root.path) else { return }
        for name in entries {
            guard let purpose = Purpose.allCases.first(where: { name.hasPrefix($0.rawValue) }),
                  Self.canonical(String(name.dropFirst(purpose.rawValue.count))) else { continue }
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard Self.owned(folder, purpose: purpose) else { continue }
            // Protected files can be unavailable while locked. Keep an
            // unremovable draft for the next launch and check the others.
            try? manager.removeItem(at: folder)
        }
    }

    func create(_ purpose: Purpose) throws -> URL {
        guard Self.isDirectory(root) else { throw StoreFailure.damaged }
        let name = purpose.rawValue + UUID().uuidString
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        return folder
    }

    private static func canonical(_ name: String) -> Bool {
        UUID(uuidString: name)?.uuidString == name
    }

    private static func isDirectory(_ url: URL) -> Bool {
        kind(url) == .typeDirectory
    }

    private static func kind(_ url: URL) -> FileAttributeType? {
        // Inspect the entry itself, including for a directory-shaped link.
        let path = url.path
        let plain = path.hasSuffix("/") ? String(path.dropLast()) : path
        return (try? FileManager.default.attributesOfItem(atPath: plain))?[.type] as? FileAttributeType
    }

    private static func owned(_ folder: URL, purpose: Purpose) -> Bool {
        guard isDirectory(folder),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        return names.allSatisfy { name in
            let item = folder.appending(path: name, directoryHint: .notDirectory)
            if purpose == .preview && name == "Attachments" { return attachments(item) }
            guard kind(item) == .typeRegular else { return false }
            switch purpose {
            case .journal: return name == "Worktact-Journal.csv"
            case .archive: return name == "Archive"
            case .preview:
                return ["check.sqlite", "check.sqlite-shm", "check.sqlite-wal", "check.sqlite-journal"].contains(name)
            }
        }
    }

    private static func attachments(_ folder: URL) -> Bool {
        guard isDirectory(folder),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        return names.allSatisfy { name in
            guard let suffix = [".jpg", ".pending"].first(where: { name.hasSuffix($0) }),
                  canonical(String(name.dropLast(suffix.count))) else { return false }
            return kind(folder.appending(path: name, directoryHint: .notDirectory)) == .typeRegular
        }
    }
}
