import Foundation
import Testing
@testable import Worktact

struct ArchiveFrameTests {
    @Test func splitRowsAcrossNonzeroDataIndices() throws {
        let input = [Data("Synthetic".utf8),Data([0,1,2,3]),Data(repeating: 255, count: 65536)]
        var bytes = Data([42])
        bytes += ArchiveFrames.marker
        for payload in input {
            bytes += try ArchiveFrames.prefix(for: payload)
            bytes += payload
        }
        var rows = try ArchiveFrames(body: bytes.dropFirst())
        for payload in input {
            let decoded = try rows.next()
            #expect(decoded == payload)
        }
        let rest = try rows.next()
        #expect(rest == nil)
    }

    @Test func unknownHeaderTruncationAndOversizeAreRejected() throws {
        #expect(throws: StoreFailure.invalid) { try ArchiveFrames(body: Data("Sample".utf8)) }
        #expect(throws: StoreFailure.invalid) { try ArchiveFrames.prefix(for: Data()) }
        for bad: [UInt8] in [[0,0,0,0],[0,0,0,3,1],[0,1,0],[255,255,255,255]] {
            var frames = try ArchiveFrames(body: ArchiveFrames.marker + Data(bad))
            #expect(throws: StoreFailure.damaged) { try frames.next() }
        }
    }
}
