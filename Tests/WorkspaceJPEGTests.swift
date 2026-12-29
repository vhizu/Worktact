import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Worktact

struct WorkspaceJPEGTests {
    private struct PhotoClock: WorkClock {
        let seconds: TimeInterval
        func now() -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
    }

    @Test @MainActor func scheduledChecklistDuringPhotoEntryRequiresReviewBeforeOneAtomicSave() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = PhotoClock(seconds: 10)
        let store = LocalRepository(root: root, clock: clock)
        let owner = WorkProfile(name: "A", zone: "UTC")
        _ = try await store.open()
        let created = try await store.commit(.save(owner), revision: 0)
        var preferences = created.preferences
        preferences.modules = [.workspace]
        let enabled = try await store.commit(.configure(preferences), revision: created.revision)
        let slot = ChecklistSchedule.Slot(id: UUID(), time: try #require(WallTime(hour: 0, minute: 1)))
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let plan = ChecklistSchedule(zone: "UTC", first: day, rhythm: .every(days: 1), slots: [slot])
        let task = ChecklistDraft.Item(id: UUID(), title: "Task", required: true)
        let list = try ChecklistTemplate(profile: owner.id, schema: .init(title: "List", items: [task], schedule: plan))
        let installed = try await store.saveWorkspace(.checklist(previous: nil, value: list), owner: owner.id,
                                                      generation: enabled.revision, staged: [:])
        let field = FormField(label: "Photo", kind: .photo, required: true)
        let form = try FormTemplate(profileID: owner.id, schema: .init(title: "Inspection", fields: [field]))
        let initial = try await store.saveWorkspace(.form(previous: nil, value: form), owner: owner.id,
                                                    generation: installed.state.revision, staged: [:]).snapshot
        let later = LocalRepository(root: root, clock: PhotoClock(seconds: 70))
        _ = try await later.open()
        let connection = WorkspaceConnection(owner: owner.id, storage: later) { change, profile, generation, staged in
            try await later.saveWorkspace(change, owner: profile, generation: generation, staged: staged)
        }
        let model = WorkspaceModel(snapshot: initial, gateway: connection, clock: clock)
        model.start(.form(template: form.id, shift: nil), locale: Locale(identifier: "en_US"))
        let editor = try #require(model.sheet)
        let encoded = try await WorkspaceJPEG.encode(pixels(), turns: 0)
        let file = try #require(connection.photos.stage(encoded, for: owner.id, preview: false))
        var draft = WorkspaceRecordDraft(previous: nil, zone: .gmt, shift: nil, now: clock.now())
        try draft.accept(source: .new(form.current), answers: [.init(fieldID: field.id, value: .photo(file))],
                         in: editor.snapshot)
        _ = try await later.refreshTracking()
        let fresh = try await later.workspace(owner.id)
        #expect(fresh.runs.count == 1 && fresh.generation > initial.generation)

        // The writer sees a newer revision before the editor receives it.
        let change = try draft.change(in: editor.snapshot)
        let rejected = await model.save(change, from: editor.snapshot)
        #expect(rejected == .stale && connection.photos.staged == [file: encoded.data])
        let absent = try await later.photo(owner.id, id: file)
        #expect(absent == nil)
        model.receive(fresh)
        let result = await model.recheckAndSave(change, in: editor)
        #expect(result == nil && connection.photos.staged.isEmpty)
        #expect(model.snapshot.generation == fresh.generation + 1 && model.snapshot.runs == fresh.runs)
        let entries = try await later.journal(.init(profile: owner.id), after: nil, generation: model.snapshot.generation)
        #expect(entries.records.count == 1 && entries.records.first?.draft.form == draft.value.form)
        let persisted = try await later.photo(owner.id, id: file)
        #expect(persisted == encoded.data)
    }

    @Test func protectedPhotoRoundTripKeepsTheOriginalOwnerAndRejectsUncleanSources() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let destination = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: destination)
        }
        let store = LocalRepository(root: root)
        _ = try await store.open()
        let owner = WorkProfile(name: "A", zone: "UTC")
        let peer = WorkProfile(name: "B", zone: "UTC")
        let created = try await store.commit(.save(owner), revision: 0)
        let selected = try await store.commit(.save(peer), revision: created.revision)
        var preferences = selected.preferences
        preferences.modules = [.workspace]
        let initial = try await store.commit(.configure(preferences), revision: selected.revision)
        let raw = try syntheticSource(pixels())
        let normalized = try await WorkspaceJPEG.prepare(raw)
        let data = try await WorkspaceJPEG.encode(normalized, turns: 1).data
        let file = UUID()
        let draft = JournalDraft(occurred: .now, zone: "UTC", title: "Photo", files: [file])
        let change = WorkspaceChange.record(id: UUID(), previous: nil, draft: draft)
        await #expect(throws: (any Error).self) {
            try await store.saveWorkspace(change, owner: owner.id, generation: initial.revision, staged: [file: raw])
        }
        let saved = try await store.saveWorkspace(change, owner: owner.id, generation: initial.revision,
                                                   staged: [file: data, UUID(): raw])
        #expect(saved.added == [file])
        let frozen = try await store.commit(.archive(owner.id, true), revision: saved.state.revision)
        let backup = try await store.export()
        let target = LocalRepository(root: destination)
        _ = try await target.open()
        let preview = try await target.report(backup)
        #expect(preview.tracking.photos == 1 && preview.state == frozen)
        let restored = try await target.restore(backup, revision: 0)
        let same = try await target.restore(backup, revision: restored.revision)
        #expect(same == restored)
        let reopened = LocalRepository(root: destination)
        _ = try await reopened.open()
        let old = try await reopened.workspace(owner.id)
        let bytes = try await reopened.photo(owner.id, id: file)
        let other = try await reopened.photo(peer.id, id: file)
        #expect(old.archived && bytes == data && other == nil)
        let clean = try #require(bytes)
        let image = try await WorkspaceJPEG.prepare(clean)
        #expect(image.width == 64 && image.height == 32)
        let folder = destination.appending(path: "Attachments")
        let paths = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(paths.filter { $0.pathExtension == "pending" }.isEmpty)
        let files = paths.filter { $0.pathExtension == "jpg" }
        #expect(files.count == 1)
        for url in files {
            let stored = try Data(contentsOf: url)
            #expect(stored == data && stored.range(of: Data("SyntheticCamera".utf8)) == nil)
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            #expect(info.isRegularFile == true && info.isSymbolicLink != true)
            try WorkspaceJPEG.validate(stored)
            var corrupt = stored
            corrupt[0] ^= 1
            try corrupt.write(to: url, options: [.atomic, .completeFileProtection])
            await #expect(throws: StoreFailure.damaged) { try await reopened.photo(owner.id, id: file) }
            await #expect(throws: (any Error).self) { try await reopened.export() }
        }
    }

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

// The fixtures below exercise only synthetic memory-backed reads.
extension WorkspaceJPEGTests {
    private actor PreviewSource {
        enum Output: Sendable {
            case missing, rejected, bytes(Data)
        }

        private var script: [Output]
        private(set) var attempts = 0
        private(set) var keys: [UUID] = []

        init(_ script: [Output]) { self.script = script }

        func read(_ id: UUID) throws -> Data? {
            attempts += 1
            keys.append(id)
            guard !script.isEmpty else { throw StoreFailure.invalid }
            switch script.removeFirst() {
            case .missing: return nil
            case .rejected: throw StoreFailure.damaged
            case .bytes(let data): return data
            }
        }
    }

    private actor DelayedPreviewSource {
        private var gate: CheckedContinuation<Void, Never>?
        private var released = false
        private(set) var cancelled: Bool?
        var waiting: Bool { gate != nil }

        func fetch(_ bytes: Data) async -> Data {
            if !released { await withCheckedContinuation { gate = $0 } }
            cancelled = Task.isCancelled
            return bytes
        }

        func release() {
            released = true
            gate?.resume()
            gate = nil
        }
    }

    private enum PreviewTestError: Error { case missingAdapter, timedOut, missingRetry }

    @MainActor private func settled(
        _ read: @MainActor () -> PhotoThumbnailState?
    ) async throws -> PhotoThumbnailState {
        for _ in 0..<200 {
            guard let state = read() else { throw PreviewTestError.missingAdapter }
            switch state {
            case .loading: try await Task.sleep(for: .milliseconds(25))
            case .ready, .unavailable: return state
            }
        }
        throw PreviewTestError.timedOut
    }

    @MainActor private func failedPreview(
        _ read: @MainActor () -> PhotoThumbnailState?
    ) async throws -> @MainActor () -> Void {
        guard case .unavailable(let retry?) = try await settled(read) else { throw PreviewTestError.missingRetry }
        return retry
    }

    @Test @MainActor func damagedPreviewStaysUnavailableUntilOneExplicitRetryForBothViews() async throws {
        let id = UUID()
        let owner = UUID()
        let bytes = try await WorkspaceJPEG.encode(pixels(), turns: 0).data
        let source = PreviewSource([.bytes(Data([0xff, 0xd8, 0x00])), .bytes(bytes)])
        let session = WorkspacePhotoSession(profile: owner) { profile, key in
            guard profile == owner else { throw StoreFailure.invalid }
            return try await source.read(key)
        }
        let access = session.access
        guard case .loading? = access.preview?(id), case .loading? = access.forms?.preview?(id) else {
            Issue.record("The two consumers must share the pending read")
            return
        }
        let retry = try await failedPreview { access.forms?.preview?(id) }
        for _ in 0..<50 {
            guard case .unavailable? = access.preview?(id), case .unavailable? = access.forms?.preview?(id) else {
                Issue.record("Rendering a failed thumbnail restarted the read")
                return
            }
        }
        #expect(await source.attempts == 1)
        retry()
        retry()
        guard case .loading? = access.preview?(id) else {
            Issue.record("Retry did not return to loading")
            return
        }
        guard case .ready = try await settled({ access.preview?(id) }),
              case .ready? = access.forms?.preview?(id) else {
            Issue.record("A repaired image did not reach both consumers")
            return
        }
        #expect(await source.keys == [id, id])
        #expect(session.staged.isEmpty)
        #expect(access.thumbnail(id) != nil)
    }

    @Test @MainActor func thrownAndMissingReadsNeedFreshRetryActions() async throws {
        let key = UUID()
        let bytes = try await WorkspaceJPEG.encode(pixels(), turns: 0).data
        let source = PreviewSource([.rejected, .missing, .bytes(bytes)])
        let session = WorkspacePhotoSession(profile: UUID()) { _, id in try await source.read(id) }
        let access = session.access
        let first = try await failedPreview { access.preview?(key) }
        first()
        let second = try await failedPreview { access.forms?.preview?(key) }
        first()
        guard case .unavailable? = access.preview?(key) else {
            Issue.record("An old action was used for a different attempt")
            return
        }
        #expect(await source.attempts == 2)
        second()
        guard case .ready = try await settled({ access.forms?.preview?(key) }) else {
            Issue.record("The newest retry action did not load the image")
            return
        }
        #expect(await source.keys == [key, key, key])
    }

    @Test @MainActor func aFailedDraftCannotRetryIntoTheNextDraftOrRevokedSession() async throws {
        let key = UUID()
        let source = PreviewSource([.missing, .rejected])
        let session = WorkspacePhotoSession(profile: UUID()) { _, id in try await source.read(id) }
        let access = session.access
        let expired = try await failedPreview { access.preview?(key) }
        session.discardDrafts()
        let current = try await failedPreview { access.forms?.preview?(key) }
        expired()
        guard case .unavailable? = access.preview?(key) else {
            Issue.record("An earlier draft controlled a new draft")
            return
        }
        session.clear()
        current()
        guard case .unavailable(nil)? = access.preview?(key),
              case .unavailable(nil)? = access.forms?.preview?(key) else {
            Issue.record("A revoked session offered another read")
            return
        }
        #expect(await source.attempts == 2)
        #expect(session.staged.isEmpty)
    }

    @Test @MainActor func failedNewPhotoCannotConfirmThePreviousPreview() async throws {
        let source = try syntheticSource(pixels())
        var finishes = 0
        let chooser = WorkspacePhotoChooser { _ in finishes += 1 }
        @MainActor func settle() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while chooser.busy && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!chooser.busy)
        }
        chooser.library { WorkspacePhotoImport(data: source) }
        try await settle()
        try #require(chooser.preview != nil)
        chooser.rotate()
        chooser.showCamera = true
        chooser.received(.cancelled)
        #expect(chooser.preview != nil && chooser.turns == 1)

        chooser.library { WorkspacePhotoImport(data: Data([0, 1, 2])) }
        #expect(chooser.preview == nil && chooser.turns == 0)
        try await settle()
        #expect(chooser.message != nil)
        chooser.confirm()
        #expect(!chooser.busy && finishes == 0)

        chooser.library { WorkspacePhotoImport(data: source) }
        try await settle()
        #expect(chooser.preview != nil && chooser.message == nil)
        chooser.showCamera = true
        chooser.received(.unavailable)
        #expect(chooser.preview == nil && chooser.message != nil)
        chooser.confirm()
        #expect(!chooser.busy && finishes == 0)
        chooser.library { WorkspacePhotoImport(data: source) }
        try await settle()
        chooser.confirm()
        try await settle()
        #expect(finishes == 1)
        chooser.stop()
    }

    @Test @MainActor func pickerReplacementsReleaseOnlyUnreferencedStagedImages() async throws {
        let session = WorkspacePhotoSession(profile: UUID())
        let access = session.access
        let image = try await WorkspaceJPEG.encode(pixels(), turns: 0)
        let first = try #require(session.stage(image, for: session.profile, preview: false))
        let next = try #require(session.stage(image, for: session.profile, preview: false))
        let saved = try #require(session.stage(image, for: session.profile, preview: false))
        session.markSaved([saved])
        let preview = try #require(session.stage(image, for: session.profile, preview: true))
        let edits = DraftPhotoSelections()
        let field = UUID()
        let picker = FormPhotoAccess(choose: { _, _ in .selected(first) }, discard: access.discard)
        let replacement = FormPhotoAccess(choose: { _, _ in .selected(next) }, discard: access.discard)
        let stale = picker.tracking(edits)
        guard case .selected = await stale.choose(.entry, field),
              case .selected = await replacement.tracking(edits).choose(.entry, field) else {
            Issue.record("A synthetic selection failed")
            return
        }
        #expect(Set(session.staged.keys) == [next])
        access.forms?.discard?(edits.finish(keeping: [next]))
        guard case .cancelled = await stale.choose(.entry, field) else {
            Issue.record("A dismissed editor reopened the picker")
            return
        }
        access.discard?([saved, preview, next])
        #expect(session.staged.isEmpty)
        guard case .unavailable(nil)? = access.preview?(first),
              case .unavailable(nil)? = access.preview?(next),
              case .ready? = access.preview?(saved),
              case .ready? = access.forms?.preview?(preview) else {
            Issue.record("Removal changed the wrong photo or left a discarded thumbnail")
            return
        }
    }

    @Test @MainActor func stagedAndTrialPreviewsRespectDiscardAndCommit() async throws {
        let session = WorkspacePhotoSession(profile: UUID())
        let access = session.access
        let image = try await WorkspaceJPEG.encode(pixels(), turns: 0)
        let trial = try #require(session.stage(image, for: session.profile, preview: true))
        let draft = try #require(session.stage(image, for: session.profile, preview: false))
        let saved = try #require(session.stage(image, for: session.profile, preview: false))
        guard case .ready? = access.forms?.preview?(trial), case .unavailable(nil)? = access.preview?(trial),
              case .ready? = access.preview?(draft), case .ready? = access.forms?.preview?(saved) else {
            Issue.record("Preview or staging scope was lost")
            return
        }
        session.markSaved([saved])
        session.discardDrafts()
        guard case .unavailable(nil)? = access.forms?.preview?(trial),
              case .unavailable(nil)? = access.preview?(draft),
              case .ready? = access.preview?(saved) else {
            Issue.record("Discard did not isolate staged, transient and committed images")
            return
        }
        session.clear()
        guard case .unavailable(nil)? = access.forms?.preview?(saved) else {
            Issue.record("A cached image survived revocation")
            return
        }
    }

    @Test @MainActor func lateValidImageCannotReplaceANewerFailureOrSurviveRevocation() async throws {
        let key = UUID()
        let data = try await WorkspaceJPEG.encode(pixels(), turns: 0).data
        for revoke in [false, true] {
            let source = DelayedPreviewSource()
            let session = WorkspacePhotoSession(profile: UUID()) { _, _ in await source.fetch(data) }
            let access = session.access
            guard case .loading? = access.preview?(key) else {
                Issue.record("Expected a pending read")
                return
            }
            for _ in 0..<200 {
                if await source.waiting { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let started = await source.waiting
            if revoke { session.clear() }
            else { session.load([key: Data([0, 1])]) }
            await source.release()
            #expect(started)
            for _ in 0..<200 {
                if await source.cancelled != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await source.cancelled == true)
            let status = try await settled { access.forms?.preview?(key) }
            guard case .unavailable(let retry) = status else {
                Issue.record("A cancelled read installed stale pixels")
                return
            }
            #expect((retry == nil) == revoke)
        }
    }
}
