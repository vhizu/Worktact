import Foundation
import Testing
@testable import Worktact

struct WorkspaceJPEGEnvelopeTests {
    /// A hand-assembled fixture with one constant 8 × 8 block for each component.
    /// The entropy stream uses a one-bit DC zero and a one-bit AC end marker.
    private func frame(width: UInt16 = 8, height: UInt16 = 8) -> Data {
        var bytes: [UInt8] = [0xff, 0xd8, 0xff, 0xdb, 0, 67, 0]
        bytes += [UInt8](repeating: 1, count: 64)
        bytes += [0xff, 0xc0, 0, 17, 8, UInt8(height >> 8), UInt8(height & 255),
                  UInt8(width >> 8), UInt8(width & 255), 3, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0]
        for table: UInt8 in [0, 0x10] {
            bytes += [0xff, 0xc4, 0, 20, table, 1]
            bytes += [UInt8](repeating: 0, count: 16)
        }
        bytes += [0xff, 0xda, 0, 12, 3, 1, 0, 2, 0, 3, 0, 0, 63, 0, 0x03, 0xff, 0xd9]
        return Data(bytes)
    }

    @Test func strippedEncodingHasOneScanAndNoTags() throws {
        let expected = frame()
        try WorkspaceJPEGEnvelope.check(expected)
        let prefix = Data([4, 5, 6])
        try WorkspaceJPEGEnvelope.check((prefix + expected).dropFirst(prefix.count))
        for tag in Array(UInt8(0xe0)...UInt8(0xef)) + [0xfe] {
            var tagged = expected
            tagged.insert(contentsOf: [0xff, tag, 0, 5, 1, 2, 3], at: 2)
            #expect(throws: WorkspaceJPEGEnvelope.Failure.self) { try WorkspaceJPEGEnvelope.check(tagged) }
            #expect(try WorkspaceJPEGEnvelope.removingEncoderTags(tagged) == expected)
        }
    }

    @Test func truncatedAndOversizedFramesAreNeverAccepted() throws {
        let bytes = frame()
        for count in 0..<bytes.count {
            #expect(throws: WorkspaceJPEGEnvelope.Failure.self) {
                try WorkspaceJPEGEnvelope.check(bytes.prefix(count))
            }
        }
        for invalid in [frame(width: 0), frame(width: 2_049), frame(height: .max),
                        Data(repeating: 0, count: WorkspaceJPEGEnvelope.limit + 1)] {
            #expect(throws: WorkspaceJPEGEnvelope.Failure.self) { try WorkspaceJPEGEnvelope.check(invalid) }
        }
        // This pass checks the envelope only. The codec independently decodes pixels.
        try WorkspaceJPEGEnvelope.check(frame(width: 2_048, height: 2_048))
    }

    @Test func rejectsSecondFrameTrailerAndPostScanTags() throws {
        let bytes = frame()
        let beforeEnd = bytes.dropLast(2)
        for invalid in [bytes + bytes, bytes + Data([0]), beforeEnd + Data([0xff, 0xfe, 0, 2, 0xff, 0xd9]),
                        beforeEnd + Data([0xff, 0xda, 0, 12, 0xff, 0xd9]), beforeEnd + Data([0xff, 0xd0, 0xff, 0xd9])] {
            #expect(throws: WorkspaceJPEGEnvelope.Failure.self) { try WorkspaceJPEGEnvelope.check(invalid) }
        }
        try WorkspaceJPEGEnvelope.check(beforeEnd + Data([0xff, 0, 0xff, 0xd9]))
    }

    @Test func invalidMarkersAndLengthsCannotAdvancePastTheBuffer() throws {
        let clean = frame()
        for segment: [UInt8] in [[0xff, 0xe1, 0, 1], [0xff, 0xe1, 255, 255],
                                 [0xff, 0xc0, 0, 2], [0xff, 0xda, 0, 2], [0xff, 0, 0, 2]] {
            var bytes = clean
            bytes.insert(contentsOf: segment, at: 2)
            #expect(throws: WorkspaceJPEGEnvelope.Failure.self) {
                _ = try WorkspaceJPEGEnvelope.removingEncoderTags(bytes)
            }
        }
    }
}
