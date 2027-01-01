import CryptoKit
import Foundation
import Testing
@testable import Worktact

struct SnapshotVersionTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

    private func framed(_ first: Data, header: Data, damaged: Bool = false) throws -> Data {
        var bytes = header
        bytes.append(try ArchiveFrames.prefix(for: first))
        bytes.append(first)
        var checksum = Data(SHA256.hash(data: bytes))
        if damaged { checksum[checksum.startIndex] ^= 1 }
        bytes.append(checksum)
        return bytes
    }

    private func example() throws -> FoundationState {
        var state = FoundationState()
        try state.apply(.save(WorkProfile(name: "Synthetic", zone: "UTC")))
        return state
    }

    private func extended(_ state: FoundationState, version: Int) throws -> Data {
        let data = try FoundationArchive.encode(state)
        var box = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        box["schema"] = version
        box["futureSetting"] = true
        return try JSONSerialization.data(withJSONObject: box)
    }

    @Test func futureFoundationFramesAreNotReplacedEvenWhenTransportIsDamaged() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let state = try example()
        let files = SnapshotFiles(directory: root)
        try files.protect(state, kind: .automatic)
        let id = try #require(try files.list().first?.id)
        let path = root.appending(path: "Automatic-\(id.uuidString).worktact")
        for schema in [1, 2, 3] {
            let first = try extended(state, version: schema)
            for header in [ArchiveFrames.marker, ArchiveFrames.extended] {
                for damaged in [false, true] {
                    let bytes = try framed(first, header: header, damaged: damaged)
                    try bytes.write(to: path)
                    #expect(throws: (any Error).self) { _ = try WorkArchive(data: bytes) }
                    #expect(throws: StoreFailure.unsupported) {
                        try files.rotate(revision: state.revision, now: .now) {
                            Issue.record("A newer snapshot cannot authorize replacement")
                            return try FoundationArchive.encode(state)
                        }
                    }
                    #expect(try Data(contentsOf: path) == bytes)
                    #expect(try files.list().map(\.id) == [id])
                }
            }
        }
    }

    @Test func anUnknownExpiredFrameBlocksTheEntireCleanupBatch() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let state = try example()
        let files = SnapshotFiles(directory: root)
        for _ in 0..<9 { try files.protect(state, kind: .automatic) }
        let before = try files.list()
        let oldest = try #require(before.sorted {
            if $0.created != $1.created { return $0.created < $1.created }
            return $0.id.uuidString > $1.id.uuidString
        }.first)
        let path = root.appending(path: "Automatic-\(oldest.id.uuidString).worktact")
        let bytes = try framed(extended(state, version: 3), header: ArchiveFrames.extended)
        try bytes.write(to: path)
        #expect(throws: StoreFailure.unsupported) { try files.rotate(state, now: .now) }
        #expect(try Set(files.list().map(\.id)) == Set(before.map(\.id)))
        #expect(try Data(contentsOf: path) == bytes)
    }

    @Test func truncatedFirstFrameIsReplacedOnlyAfterAValidatedWrite() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SnapshotFiles(directory: root)
        let state = try example()
        let first = try FoundationArchive.encode(state)
        try files.protect(first, kind: .automatic)
        for header in [ArchiveFrames.marker, ArchiveFrames.extended] {
            let bytes = try framed(first, header: header)
            for n in [header.count - 1, header.count, header.count + 2, header.count + 4 + first.count / 2] {
                let id = try #require(try files.list().first?.id)
                let path = root.appending(path: "Automatic-\(id.uuidString).worktact")
                let truncated = Data(bytes.prefix(n))
                try truncated.write(to: path)
                #expect(throws: StoreFailure.stale) {
                    try files.rotate(revision: state.revision, now: .now,
                                     validateForCleanup: { _ in throw StoreFailure.stale }) { first }
                }
                #expect(try Data(contentsOf: path) == truncated)
                try files.rotate(state, now: .now)
                let after = try files.list()
                #expect(after.count == 1)
                let next = try #require(after.first)
                #expect(next.id != id)
                #expect(try FoundationArchive.decode(files.read(next)) == state)
            }
        }
    }

    @Test func recognizedInnerSchemaStillRecoversFromTransportDamage() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var state = try example()
        let files = SnapshotFiles(directory: root)
        for day: WeekStart? in [nil, .monday] {
            state.preferences.weekStart = day
            for header in [ArchiveFrames.marker, ArchiveFrames.extended] {
                if try files.list().isEmpty { try files.protect(state, kind: .automatic) }
                let prior = try #require(try files.list().first)
                let path = root.appending(path: "Automatic-\(prior.id.uuidString).worktact")
                try framed(FoundationArchive.encode(state), header: header, damaged: true).write(to: path)
                try files.rotate(state, now: .now)
                let next = try #require(try files.list().first)
                #expect(next.id != prior.id)
                #expect(try FoundationArchive.decode(files.read(next)) == state)
                #expect(try files.list().count == 1)
            }
        }
    }
}
