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
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]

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
                thumbnail: { [weak self] id in self?.thumbnail(id, includePreview: true) }
            )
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

    /// Call once at the end of the outer editor, never on temporary sheet hiding.
    func discardDrafts() {
        draftGeneration = UUID()
        cancel()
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

    private func resetCache() {
        for task in jobs.values { task.cancel() }
        jobs.removeAll()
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
        var image: Image?
    }

    private actor ThumbnailWorker {
        func make(_ bytes: Data) throws -> CGImage {
            try Task.checkCancellation()
            return try WorkspaceJPEG.thumbnail(bytes)
        }
    }

    private func thumbnail(_ id: UUID, includePreview: Bool = false) -> Image? {
        guard live else { return nil }
        _ = revision
        if includePreview, let preview = previews.object(forKey: id as NSUUID) {
            return Image(uiImage: preview)
        }
        if let slot = cache.object(forKey: id as NSUUID) { return slot.image }
        let local = staged[id] ?? saved[id]
        guard local != nil || read != nil else { return nil }
        let slot = Slot()
        cache.setObject(slot, forKey: id as NSUUID)
        let job = UUID()
        jobs[job] = Task { @MainActor [weak self, weak slot, worker, read, profile] in
            defer {
                self?.jobs[job] = nil
                if let self, let slot, slot.image == nil, self.cache.object(forKey: id as NSUUID) === slot {
                    self.cache.removeObject(forKey: id as NSUUID)
                }
            }
            guard slot != nil, self?.live == true, !Task.isCancelled else { return }
            let bytes: Data
            if let local { bytes = local }
            else {
                guard let read, let loaded = try? await read(profile, id),
                      !Task.isCancelled, slot != nil, self?.live == true else { return }
                bytes = loaded
            }
            let result = try? await worker.make(bytes)
            guard let result, let self, self.live, let slot, !Task.isCancelled,
                  self.cache.object(forKey: id as NSUUID) === slot else { return }
            slot.image = Image(uiImage: UIImage(cgImage: result))
        }
        return slot.image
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
            slot.image = Image(uiImage: thumbnail)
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
