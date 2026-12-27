import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Worktact

struct WorkspaceJPEGTests {
    @Test func importedFileIsReadOnlyWithinTheInputBudget() throws {
        let path = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let bytes = try syntheticSource(pixels())
        try bytes.write(to: path, options: [.withoutOverwriting, .completeFileProtection])
        defer { try? FileManager.default.removeItem(at: path) }
        let imported = try WorkspacePhotoImport.read(path)
        #expect(imported.data == bytes)
        let handle = try FileHandle(forWritingTo: path)
        try handle.truncate(atOffset: UInt64(WorkspaceJPEG.maxInputBytes) + 1)
        try handle.close()
        #expect(throws: WorkspaceJPEG.Failure.oversized) { try WorkspacePhotoImport.read(path) }
    }

    private func pixels(width: Int = 64, height: Int = 32) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let canvas = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.setFillColor(gray: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        return try #require(canvas.makeImage())
    }

    private func syntheticSource(_ image: CGImage) throws -> Data {
        let buffer = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(
            buffer as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
        ))
        let tags: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFSoftware: "SyntheticCamera"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "SyntheticNote"]
        ]
        CGImageDestinationAddImage(encoder, image, tags as CFDictionary)
        try #require(CGImageDestinationFinalize(encoder))
        return buffer as Data
    }

    @Test func libraryOrientationAndMetadataAreFlattenedIntoOneBoundedImage() async throws {
        let raw = try syntheticSource(pixels(width: 4_096, height: 1_024))
        #expect(raw.range(of: Data("SyntheticCamera".utf8)) != nil)
        #expect(throws: WorkspaceJPEG.Failure.self) { try WorkspaceJPEG.validate(raw) }
        let preview = try await WorkspaceJPEG.prepare(raw)
        #expect(preview.width == 512 && preview.height == 2_048)
        let encoded = try await WorkspaceJPEG.encode(preview, turns: 0)
        #expect(encoded.data.count <= 4 * 1_024 * 1_024)
        #expect(encoded.data.range(of: Data("SyntheticCamera".utf8)) == nil)
        #expect(encoded.data.range(of: Data("SyntheticNote".utf8)) == nil)
        try WorkspaceJPEG.validate(encoded.data)
        let source = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 1)
        let info = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(info[kCGImagePropertyGPSDictionary] == nil)
        #expect(info[kCGImagePropertyExifDictionary] == nil)
        #expect(info[kCGImagePropertyTIFFDictionary] == nil)
        #expect(encoded.thumbnail.width == 80 && encoded.thumbnail.height == 320)
    }

    @Test func cameraAndUserRotationPreserveDimensionsAndNormalizeMirroring() async throws {
        let image = try pixels()
        let preview = try await WorkspaceJPEG.prepareCamera(image, orientation: .rightMirrored)
        #expect(preview.width == 32 && preview.height == 64)
        let rotated = try await WorkspaceJPEG.encode(preview, turns: 1)
        try WorkspaceJPEG.validate(rotated.data)
        #expect(rotated.thumbnail.width == 64 && rotated.thumbnail.height == 32)
        let normal = try await WorkspaceJPEG.prepareCamera(image, orientation: .up)
        let mirrored = try await WorkspaceJPEG.prepareCamera(image, orientation: .upMirrored)
        let first = try await WorkspaceJPEG.encode(normal, turns: 0)
        let second = try await WorkspaceJPEG.encode(mirrored, turns: 0)
        #expect(first.data != second.data)
    }

    @Test func restoreRejectsConcatenationTruncationMetadataAndBadInputs() async throws {
        let valid = try await WorkspaceJPEG.encode(pixels(), turns: 0).data
        var injected = valid
        injected.insert(contentsOf: [0xff, 0xe1, 0, 8, 69, 120, 105, 102, 0, 0], at: 2)
        for invalid in [valid + valid, valid.dropLast(1), injected, Data(), Data([0, 1])] {
            #expect(throws: WorkspaceJPEG.Failure.self) { try WorkspaceJPEG.validate(invalid) }
        }
        await #expect(throws: WorkspaceJPEG.Failure.self) {
            _ = try await WorkspaceJPEG.prepare(Data([0, 1, 2]))
        }
    }

    @Test @MainActor func previewCannotBePersistedAndRevocationDisablesCapturedAccess() async throws {
        let a = WorkspacePhotoSession(profile: UUID())
        let b = WorkspacePhotoSession(profile: UUID())
        let access = a.access
        let encoded = try await WorkspaceJPEG.encode(pixels(), turns: 0)
        #expect(a.stage(encoded, for: b.profile, preview: false) == nil)
        let trial = try #require(a.stage(encoded, for: a.profile, preview: true))
        #expect(a.staged.isEmpty)
        #expect(access.forms?.thumbnail?(trial) != nil)
        #expect(access.thumbnail(trial) == nil)
        let id = try #require(a.stage(encoded, for: a.profile, preview: false))
        #expect(a.staged == [id: encoded.data])
        #expect(b.access.thumbnail(id) == nil)
        a.markSaved([id])
        a.discardDrafts()
        #expect(a.staged.isEmpty)
        #expect(access.thumbnail(id) != nil)
        #expect(access.forms?.thumbnail?(trial) == nil)
        a.clear()
        a.load([id: encoded.data])
        #expect(a.stage(encoded, for: a.profile, preview: false) == nil)
        #expect(access.thumbnail(id) == nil)
        guard case .cancelled = await access.choose(.record(UUID())) else {
            Issue.record("A revoked access handle returned a selection")
            return
        }
    }

    private actor TemporaryReadFailure {
        var attempts = 0

        func fetch(_ data: Data) throws -> Data {
            attempts += 1
            if attempts == 1 { throw StoreFailure.invalid }
            return data
        }
    }

    @Test @MainActor func failedReadDoesNotPoisonTheThumbnailCache() async throws {
        let key = UUID()
        let data = try await WorkspaceJPEG.encode(pixels(), turns: 0).data
        let source = TemporaryReadFailure()
        let session = WorkspacePhotoSession(profile: UUID()) { _, _ in try await source.fetch(data) }
        let access = session.access
        #expect(access.thumbnail(key) == nil)
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(25))
            if access.thumbnail(key) != nil { break }
        }
        #expect(access.thumbnail(key) != nil)
        let attempts = await source.attempts
        #expect(attempts == 2)
        session.clear()
        #expect(access.thumbnail(key) == nil)
    }

    @Test @MainActor func noPresenterMeansNoImplicitPermissionPromptOrSelection() async throws {
        let session = WorkspacePhotoSession(profile: UUID())
        guard case .failure = await session.access.choose(.object(UUID())) else {
            Issue.record("A missing presentation host must fail closed")
            return
        }
        let input = try await WorkspaceJPEG.encode(pixels(), turns: 0)
        let id = try #require(session.stage(input, for: session.profile, preview: false))
        session.discardDrafts()
        #expect(session.staged.isEmpty)
        #expect(session.access.thumbnail(id) == nil)
    }
}
