import Foundation
import Testing
@testable import Worktact

struct WorkArchiveTests {
    @Test func duplicateOrUnknownEnvelopeKeysAreRejectedEvenWithValidDigest() throws {
        let data = try FoundationArchive.encode(FoundationState())
        let original = String(decoding: data, as: UTF8.self)
        for extra in [#""schema":1"#, #""sch\u0065ma":1"#, #""futureFlag":false"#] {
            let corrupt = Data(("{" + extra + "," + original.dropFirst()).utf8)
            #expect(throws: StoreFailure.damaged) { try WorkArchive(data: corrupt) }
        }
    }

    @Test func protectedMappingStreamsBeyondSingleRecordLimit() throws {
        var state = FoundationState()
        let profile = WorkProfile(name: "Sample", zone: "UTC")
        try state.apply(.save(profile))
        let period = try WallPeriod(id: UUID(), start: #require(WallTime(hour: 8)),
                                    end: #require(WallTime(hour: 9)), endDayOffset: 0)
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: String(repeating: "x", count: 65536),
                                     colorRGB: 0x222222, periods: [period])
        let item = TrackingRecord.type(ShiftTypeRecord(profile: profile.id, snapshot: type,
                                                       created: .distantPast, current: true))
        let rows = 256
        let data = try WorkArchive.encode(state) { append in
            for _ in 0..<rows { try append(item) }
        }
        #expect(data.count > FoundationArchive.maximumBytes)
        var reader = try WorkArchive(data: data)
        #expect(reader.state == state)
        var seen = 0
        while let row = try reader.next() {
            guard row == item else { throw StoreFailure.damaged }
            seen += 1
        }
        #expect(seen == rows)
    }

    @Test func legacyEmptyStreamAndIntegrity() throws {
        let state = FoundationState()
        let small = try WorkArchive.encode(state) { _ in }
        let decoded = try FoundationArchive.decode(small)
        #expect(decoded == state)
        var base = try WorkArchive(data: small)
        let empty = try base.next()
        #expect(empty == nil)
        let item = TrackingRecord.policy(TrackingPolicy(profile: UUID(), zone: "UTC"))
        let stream = try WorkArchive.encode(state) { try $0(item) }
        var damaged = Data(stream)
        damaged[damaged.count - 33] ^= 1
        for input in [damaged, stream.dropLast(1), stream + Data([42])] {
            #expect(throws: StoreFailure.damaged) { try WorkArchive(data: input) }
        }
        #expect(throws: StoreFailure.stale) {
            try WorkArchive.encode(state) { append in
                try append(item)
                throw StoreFailure.stale
            }
        }
    }
}
