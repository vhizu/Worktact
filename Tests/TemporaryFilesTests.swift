import Foundation
import Testing
@testable import Worktact

struct TemporaryFilesTests {
    private let manager = FileManager.default

    private func sandbox(_ body: (URL) throws -> Void) throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        try body(root)
    }

    private func write(_ directory: URL, _ name: String) throws {
        try Data("Synthetic".utf8).write(to: directory.appending(path: name), options: .withoutOverwriting)
    }

    @Test func coldStartReclaimsOnlyRecognizableInterruptedDrafts() throws {
        try sandbox { root in
            let previous = TemporaryFiles(root: root)
            let journal = try previous.create(.journal)
            #expect(journal.lastPathComponent.hasPrefix("Journal-"))
            try write(journal, "Worktact-Journal.csv")
            let archive = try previous.create(.archive)
            try write(archive, "Archive")
            let preview = try previous.create(.preview)
            for file in ["check.sqlite", "check.sqlite-wal", "check.sqlite-shm", "check.sqlite-journal"] {
                try write(preview, file)
            }
            let assets = preview.appending(path: "Attachments")
            try manager.createDirectory(at: assets, withIntermediateDirectories: false)
            let key = UUID().uuidString
            try write(assets, key + ".jpg")
            try write(assets, key + ".pending")
            _ = try previous.create(.archive)
            _ = try previous.create(.preview)
            _ = try previous.create(.journal)
            #expect(try manager.contentsOfDirectory(atPath: root.path).count == 6)

            _ = TemporaryFiles(root: root)
            #expect(try manager.contentsOfDirectory(atPath: root.path).isEmpty)
            _ = TemporaryFiles(root: root)
            #expect(try manager.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    @Test func unrecognizedContentsKeepTheEntireDirectory() throws {
        try sandbox { root in
            let previous = TemporaryFiles(root: root)
            let mixed = try previous.create(.journal)
            try write(mixed, "Worktact-Journal.csv")
            try write(mixed, "Other")
            let nested = try previous.create(.preview)
            let assets = nested.appending(path: "Attachments")
            try manager.createDirectory(at: assets, withIntermediateDirectories: false)
            try write(assets, "Other.jpg")
            try write(nested, "check.sqlite")
            let unexpected = try previous.create(.archive)
            try manager.createDirectory(at: unexpected.appending(path: "Archive"), withIntermediateDirectories: false)
            let ordinary = UUID().uuidString
            try write(root, ordinary)
            try write(root, "Journal-" + UUID().uuidString)
            let names = [UUID().uuidString, "Journal-", "Worktact-Buffer-" + UUID().uuidString + ".bak",
                         "Worktact-Preview-invalid", "Journal-" + UUID().uuidString + "-extra"]
            for name in names {
                try manager.createDirectory(at: root.appending(path: name), withIntermediateDirectories: false)
            }
            let before = try manager.subpathsOfDirectory(atPath: root.path).sorted()
            let owned = try previous.create(.archive)
            try write(owned, "Archive")
            _ = TemporaryFiles(root: root)
            #expect(try manager.subpathsOfDirectory(atPath: root.path).sorted() == before)
            #expect(try Data(contentsOf: mixed.appending(path: "Worktact-Journal.csv")) == Data("Synthetic".utf8))
        }
    }

    @Test func recoveringOneContainerDoesNotTouchAnAdjacentLiveExport() throws {
        try sandbox { parent in
            let root = parent.appending(path: "Worktact")
            try manager.createDirectory(at: root, withIntermediateDirectories: false)
            let export = try TemporaryFiles(root: parent).create(.journal)
            try write(export, "Worktact-Journal.csv")
            let space = TemporaryFiles(root: root)
            let old = try space.create(.journal)
            try write(old, "Worktact-Journal.csv")
            _ = TemporaryFiles(root: root)
            #expect(!manager.fileExists(atPath: old.path))
            #expect(try Data(contentsOf: export.appending(path: "Worktact-Journal.csv")) == Data("Synthetic".utf8))
        }
    }

    @Test func recoveryLeavesLinksAndTheirTargetsAlone() throws {
        try sandbox { parent in
            let root = parent.appending(path: "Drafts")
            let target = parent.appending(path: "Separate")
            try manager.createDirectory(at: root, withIntermediateDirectories: false)
            try manager.createDirectory(at: target, withIntermediateDirectories: false)
            try write(target, "Worktact-Journal.csv")
            let previous = TemporaryFiles(root: root)
            let top = root.appending(path: "Journal-" + UUID().uuidString)
            let preview = try previous.create(.preview)
            let child = preview.appending(path: "Attachments")
            let file = try previous.create(.archive).appending(path: "Archive")
            let original = target.appending(path: "Worktact-Journal.csv")
            try manager.createSymbolicLink(at: top, withDestinationURL: target)
            try manager.createSymbolicLink(at: child, withDestinationURL: target)
            try manager.createSymbolicLink(at: file, withDestinationURL: original)
            _ = TemporaryFiles(root: root)
            for link in [top, child, file] {
                #expect(try !manager.destinationOfSymbolicLink(atPath: link.path).isEmpty)
            }
            #expect(try Data(contentsOf: original) == Data("Synthetic".utf8))
        }
    }

    @Test func openingRepositoriesPreservesLiveTemporaryFiles() async throws {
        let container = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: container) }
        let folder = try TemporaryFiles.shared.create(.journal)
        defer { try? manager.removeItem(at: folder) }
        try write(folder, "Worktact-Journal.csv")
        for _ in 0..<2 {
            let repository = LocalRepository(root: container.appending(path: UUID().uuidString))
            _ = try await repository.open()
            let data = try await repository.export()
            _ = try await repository.report(data)
            #expect(try Data(contentsOf: folder.appending(path: "Worktact-Journal.csv")) == Data("Synthetic".utf8))
        }
    }
}
