import Observation
import SwiftUI
import UIKit

/// One instance per profile and presenting scene. Never repurpose an old session.
@MainActor @Observable
final class WorkspacePhotoSession {
    let profile: UUID
    private let read: (@Sendable (UUID, UUID) async throws -> Data?)?
    private(set) var staged: [UUID: Data] = [:]

    private var live = true
    private var revision = UUID()
    @ObservationIgnored private var draftGeneration = UUID()
    @ObservationIgnored private var saved: [UUID: Data] = [:]
    @ObservationIgnored private weak var anchor: WorkspacePhotoAnchor?
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private let cache = NSCache<NSUUID, Slot>()
    @ObservationIgnored private let previews = NSCache<NSUUID, UIImage>()
    @ObservationIgnored private let worker = ThumbnailWorker()
    /// Retain unresolved slots across redraws. Eviction from the image cache
    /// must not strand a spinner or automatically repeat a failed read.
    @ObservationIgnored private var unresolved: [UUID: Slot] = [:]

    init(profile: UUID, read: (@Sendable (UUID, UUID) async throws -> Data?)? = nil) {
        self.profile = profile
        self.read = read
        cache.countLimit = 56
        previews.countLimit = 12
    }

    var access: WorkspaceAttachments {
        WorkspaceAttachments(
            profile: profile,
            choose: { [weak self] _ in
                guard let self else { return .cancelled }
                return await self.choose(preview: false)
            },
            thumbnail: { [weak self] id in self?.thumbnail(id) },
            forms: FormPhotoAccess(
                choose: { [weak self] purpose, _ in
                    guard let self else { return .cancelled }
                    return await self.choose(preview: purpose == .preview)
                },
                thumbnail: { [weak self] id in self?.thumbnail(id, includePreview: true) },
                preview: { [weak self] id in
                    self?.preview(id, includePreview: true) ?? .unavailable(retry: nil)
                },
                discard: { [weak self] ids in self?.discard(ids) }
            ),
            preview: { [weak self] id in self?.preview(id) ?? .unavailable(retry: nil) },
            discard: { [weak self] ids in self?.discard(ids) }
        )
    }

    /// Replace the authorized snapshot. Decode serially, on demand, off the main actor.
    func load(_ bytes: [UUID: Data]) {
        guard live else { return }
        resetCache()
        saved = bytes
        revision = UUID()
    }

    /// Call only after the host has committed these IDs for this profile.
    func markSaved(_ ids: Set<UUID>) {
        guard live else { return }
        for id in ids {
            if let bytes = staged.removeValue(forKey: id), read == nil { saved[id] = bytes }
        }
    }

    /// Only the editor's uncommitted bytes can be released here. Persisted
    /// history, previews and other selections retain their own lifetime.
    private func discard(_ ids: Set<UUID>) {
        guard live else { return }
        for id in ids where staged[id] != nil {
            staged.removeValue(forKey: id)
            unresolved.removeValue(forKey: id)?.job?.cancel()
            cache.removeObject(forKey: id as NSUUID)
        }
    }

    /// Call once at the end of the outer editor, never on temporary sheet hiding.
    func discardDrafts() {
        draftGeneration = UUID()
        cancel()
        resetRequests()
        for id in staged.keys { cache.removeObject(forKey: id as NSUUID) }
        staged.removeAll()
        previews.removeAllObjects()
        revision = UUID()
    }

    /// Revocation includes callbacks captured by nested editors and late picker results.
    func clear() {
        live = false
        anchor = nil
        discardDrafts()
        saved.removeAll()
        resetCache()
    }

    private func resetRequests() {
        for slot in unresolved.values { slot.job?.cancel() }
        unresolved.removeAll()
    }

    private func resetCache() {
        resetRequests()
        cache.removeAllObjects()
    }

    func attach(_ view: WorkspacePhotoAnchor) {
        guard live, anchor !== view else { return }
        cancel()
        anchor = view
    }

    func detach(_ view: WorkspacePhotoAnchor) {
        guard anchor === view else { return }
        anchor = nil
        cancel()
    }

    @MainActor @Observable
    fileprivate final class Slot {
        var state = PhotoThumbnailState.loading
        @ObservationIgnored var job: Task<Void, Never>?
        @ObservationIgnored var attempt = UUID()
        @ObservationIgnored var allowsPullRetry = true
    }

    private actor ThumbnailWorker {
        func make(_ bytes: Data) throws -> CGImage {
            try Task.checkCancellation()
            return try WorkspaceJPEG.thumbnail(bytes)
        }
    }

    private func preview(_ id: UUID, includePreview: Bool = false) -> PhotoThumbnailState {
        guard live else { return .unavailable(retry: nil) }
        _ = revision
        if let preview = previews.object(forKey: id as NSUUID) {
            return includePreview ? .ready(Image(uiImage: preview)) : .unavailable(retry: nil)
        }
        if let slot = unresolved[id] ?? cache.object(forKey: id as NSUUID) { return slot.state }
        guard staged[id] != nil || saved[id] != nil || read != nil else { return .unavailable(retry: nil) }
        let slot = Slot()
        unresolved[id] = slot
        start(id, slot: slot)
        return slot.state
    }

    /// Legacy consumers poll for an optional Image. A later poll may request
    /// one recovery attempt. The state-aware views never use this path.
    private func thumbnail(_ id: UUID, includePreview: Bool = false) -> Image? {
        switch preview(id, includePreview: includePreview) {
        case .ready(let image): return image
        case .loading: return nil
        case .unavailable(let retry):
            if let retry, let slot = unresolved[id], slot.allowsPullRetry {
                slot.allowsPullRetry = false
                Task { @MainActor in retry() }
            }
            return nil
        }
    }

    private func start(_ id: UUID, slot: Slot) {
        let local = staged[id] ?? saved[id]
        let attempt = UUID()
        slot.attempt = attempt
        slot.job = Task { @MainActor [weak self, weak slot, worker, read, profile] in
            guard slot != nil, self?.live == true, !Task.isCancelled else { return }
            do {
                let bytes: Data
                if let local { bytes = local }
                else {
                    guard let read, let loaded = try await read(profile, id) else { throw JournalIssue.missingLink }
                    bytes = loaded
                }
                try Task.checkCancellation()
                let result = try await worker.make(bytes)
                guard !Task.isCancelled, let self, self.live, let slot,
                      self.unresolved[id] === slot, slot.attempt == attempt else { return }
                slot.job = nil
                self.unresolved[id] = nil
                self.cache.setObject(slot, forKey: id as NSUUID)
                slot.state = .ready(Image(uiImage: UIImage(cgImage: result)))
            } catch {
                guard !Task.isCancelled, let self, self.live, let slot,
                      self.unresolved[id] === slot, slot.attempt == attempt else { return }
                slot.job = nil
                slot.state = .unavailable(retry: { [weak self, weak slot] in
                    guard let self, self.live, let slot, self.unresolved[id] === slot,
                          slot.attempt == attempt, case .unavailable = slot.state else { return }
                    slot.allowsPullRetry = false
                    slot.state = .loading
                    self.start(id, slot: slot)
                })
            }
        }
    }

    private enum Resolution: Sendable {
        case closed, unavailable, confirmed(UUID)
    }

    private struct Request {
        let id: UUID
        let preview: Bool
        let controller: WorkspacePhotoController
        let continuation: CheckedContinuation<Resolution, Never>
    }

    private func choose(preview: Bool) async -> FormPhotoAccess.Outcome {
        guard live, !Task.isCancelled else { return .cancelled }
        guard pending == nil, let presenter = anchor?.presenter else {
            return .failure("Не удалось открыть выбор фото. Закройте другое окно и повторите попытку.")
        }
        let id = UUID()
        let generation = draftGeneration
        let result: Resolution = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let chooser = WorkspacePhotoChooser { [weak self] result in
                    self?.finish(id, result: result)
                }
                let controller = WorkspacePhotoController(rootView: WorkspacePhotoSheet(chooser: chooser))
                controller.modalPresentationStyle = .pageSheet
                controller.isModalInPresentation = true
                controller.closed = { [weak self] in self?.cancel(id) }
                pending = Request(id: id, preview: preview, controller: controller, continuation: continuation)
                presenter.present(controller, animated: true)
                if controller.presentingViewController == nil {
                    resolve(.unavailable)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
        guard live, generation == draftGeneration, !Task.isCancelled else {
            if case .confirmed(let key) = result {
                staged.removeValue(forKey: key)
                cache.removeObject(forKey: key as NSUUID)
                previews.removeObject(forKey: key as NSUUID)
            }
            return .cancelled
        }
        switch result {
        case .closed: return .cancelled
        case .unavailable: return .failure("Не удалось открыть выбор фото. Закройте другое окно и повторите попытку.")
        case .confirmed(let id):
            guard preview ? previews.object(forKey: id as NSUUID) != nil : staged[id] != nil else {
                return .cancelled
            }
            return .selected(id)
        }
    }

    private func finish(_ id: UUID, result: WorkspaceJPEG.Result?) {
        guard let request = pending, request.id == id else { return }
        guard live, let result, !request.controller.isBeingDismissed,
              request.controller.presentingViewController != nil,
              let key = stage(result, for: profile, preview: request.preview) else {
            resolve(.closed)
            return
        }
        resolve(.confirmed(key))
    }

    /// Only WorkspaceJPEG can construct a processed result.
    func stage(_ result: WorkspaceJPEG.Result, for profile: UUID, preview: Bool) -> UUID? {
        guard live, profile == self.profile else { return nil }
        let key = UUID()
        let thumbnail = UIImage(cgImage: result.thumbnail)
        if preview {
            // Test filling has no full-size bytes and no route to staging or persistence.
            previews.setObject(thumbnail, forKey: key as NSUUID)
        } else {
            staged[key] = result.data
            let slot = Slot()
            slot.state = .ready(Image(uiImage: thumbnail))
            cache.setObject(slot, forKey: key as NSUUID)
        }
        return key
    }

    private func cancel(_ id: UUID? = nil) {
        guard id == nil || pending?.id == id else { return }
        resolve(.closed)
    }

    private func resolve(_ result: Resolution) {
        guard let request = pending else { return }
        pending = nil
        let controller = request.controller
        controller.closed = nil
        controller.rootView.chooser.stop()
        if !controller.isBeingDismissed, let parent = controller.presentingViewController,
           parent.presentedViewController === controller {
            // Dismiss from the parent to also close a system picker above the review.
            parent.dismiss(animated: live)
        }
        request.continuation.resume(returning: result)
    }
}
