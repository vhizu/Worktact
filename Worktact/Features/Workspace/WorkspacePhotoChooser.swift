import AVFoundation
import CoreTransferable
import ImageIO
import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The URL is valid only inside the import closure. Accept a single
/// system-granted file, and never retain the URL or ask for library access.
struct WorkspacePhotoImport: Transferable, Sendable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            try Self.read(file.file)
        }
    }

    static func read(_ url: URL) throws -> Self {
        let limit = WorkspaceJPEG.maxInputBytes
        let metadata = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard url.isFileURL, metadata.isRegularFile == true, metadata.isSymbolicLink != true,
              let count = metadata.fileSize, count > 0 else { throw WorkspaceJPEG.Failure.invalid }
        guard count <= limit else { throw WorkspaceJPEG.Failure.oversized }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        data.reserveCapacity(count)
        while true {
            try Task.checkCancellation()
            guard let part = try file.read(upToCount: min(64 * 1024, count + 1 - data.count)),
                  !part.isEmpty else { break }
            guard data.count + part.count <= count else { throw WorkspaceJPEG.Failure.oversized }
            data.append(part)
        }
        guard data.count == count else { throw WorkspaceJPEG.Failure.invalid }
        return Self(data: data)
    }
}

@MainActor @Observable
final class WorkspacePhotoChooser {
    private(set) var active = true
    private(set) var busy = false
    private(set) var preview: CGImage?
    private(set) var message: LocalizedStringKey?
    private(set) var turns = 0
    var showCamera = false

    private let finish: @MainActor (WorkspaceJPEG.Result?) -> Void
    @ObservationIgnored private var job: Task<Void, Never>?

    init(finish: @escaping @MainActor (WorkspaceJPEG.Result?) -> Void) {
        self.finish = finish
    }

    func stop() {
        active = false
        job?.cancel()
        job = nil
        preview = nil
        showCamera = false
    }

    func cancel() {
        guard active else { return }
        finish(nil)
    }

    private func rejectSource(_ reason: LocalizedStringKey) {
        preview = nil
        turns = 0
        message = reason
    }

    func camera() {
        guard active, !busy else { return }
        guard UIImagePickerController.isSourceTypeAvailable(.camera),
              let purpose = Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String,
              !purpose.isEmpty else {
            rejectSource("Камера недоступна. Выберите снимок из фототеки.")
            return
        }
        message = nil
        busy = true
        job = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let granted: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: granted = true
            case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .video)
            default: granted = false
            }
            guard let self, self.active, !Task.isCancelled else { return }
            self.busy = false
            if granted && UIImagePickerController.isSourceTypeAvailable(.camera) {
                self.showCamera = true
            } else if AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                self.rejectSource("Доступ к камере запрещён. Разрешите его в настройках iOS или выберите снимок из фототеки.")
            } else {
                self.rejectSource("Камера недоступна. Выберите снимок из фототеки.")
            }
        }
    }

    func received(_ capture: WorkspaceCamera.Capture) {
        guard active, showCamera else { return }
        showCamera = false
        switch capture {
        case .cancelled: break
        case .unavailable: rejectSource("Камера недоступна. Выберите снимок из фототеки.")
        case .photo(let image, let orientation):
            read { try await WorkspaceJPEG.prepareCamera(image, orientation: orientation) }
        }
    }

    func library(_ load: @escaping @MainActor () async throws -> WorkspacePhotoImport?) {
        read {
            guard let imported = try await load() else {
                throw WorkspaceJPEG.Failure.invalid
            }
            try Task.checkCancellation()
            return try await WorkspaceJPEG.prepare(imported.data)
        }
    }

    private func read(_ load: @escaping @MainActor () async throws -> CGImage) {
        guard active, !busy else { return }
        // A concrete new selection supersedes the previous preview even if
        // decoding fails. Cancelling the source picker never calls read.
        preview = nil
        turns = 0
        message = nil
        busy = true
        job = Task { @MainActor [weak self] in
            defer { self?.busy = false }
            do {
                try Task.checkCancellation()
                let image = try await load()
                guard let self, self.active, !Task.isCancelled else { return }
                self.preview = image
                self.turns = 0
            } catch is CancellationError {
                return
            } catch WorkspaceJPEG.Failure.oversized {
                self?.message = "Снимок слишком большой. Выберите изображение меньшего размера."
            } catch {
                self?.message = "Не удалось открыть снимок. Выберите доступную фотографию в формате JPEG, HEIF или PNG."
            }
        }
    }

    func rotate() {
        guard active, !busy, preview != nil else { return }
        turns = (turns + 1) % 4
    }

    func confirm() {
        guard active, !busy, let preview else { return }
        busy = true
        message = nil
        job = Task { @MainActor [weak self, turns] in
            defer { self?.busy = false }
            do {
                let result = try await WorkspaceJPEG.encode(preview, turns: turns)
                guard let self, self.active, !Task.isCancelled else { return }
                self.finish(result)
            } catch is CancellationError {
                return
            } catch {
                self?.message = "Не удалось подготовить фотографию. Повторите попытку или выберите другой снимок."
            }
        }
    }
}

struct WorkspacePhotoSheet: View {
    @Bindable var chooser: WorkspacePhotoChooser
    @State private var item: PhotosPickerItem?
    @State private var obscured = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Mono.Space.inset) {
                    if let photo = chooser.preview {
                        Image(decorative: photo, scale: 1, orientation: orientation)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 400)
                            .clipShape(.rect(cornerRadius: Mono.controlRadius))
                            .accessibilityElement()
                            .accessibilityLabel("Предпросмотр фотографии")
                            .accessibilityValue(rotation)
                            .accessibilityHidden(obscured)
                            .opacity(obscured ? 0 : 1)
                            .privacySensitive()
                        Button(action: chooser.rotate) {
                            Label("Повернуть вправо", systemImage: "rotate.right")
                        }
                        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                        .accessibilityIdentifier("workspace.photo.rotate")
                    } else {
                        MonoCard {
                            Label("Добавить фотографию", systemImage: "photo")
                                .font(Mono.heading)
                                .accessibilityAddTraits(.isHeader)
                            Text("Выберите один снимок или сделайте новый. Перед добавлением его можно проверить и повернуть.")
                                .font(Mono.detail)
                        }
                    }
                    if chooser.busy { MonoLoading(title: "Подготовка снимка") }
                    if let message = chooser.message { MonoWarning(message) }
                    PhotosPicker(selection: $item, matching: .images, preferredItemEncoding: .current) {
                        Label("Выбрать из фототеки", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                    .accessibilityIdentifier("workspace.photo.library")
                    Button(action: chooser.camera) {
                        Label("Сделать снимок", systemImage: "camera")
                    }
                    .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                    .accessibilityIdentifier("workspace.photo.camera")
                    Text("Вложение будет создано без геометки и данных камеры. Оригинал не изменится.")
                        .foregroundStyle(Mono.muted)
                        .font(Mono.detail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(Mono.Space.inset)
            }
            .disabled(chooser.busy || !chooser.active)
            .background(Mono.background)
            .safeAreaInset(edge: .bottom) {
                if chooser.preview != nil {
                    Button("Добавить фотографию", action: chooser.confirm)
                        .buttonStyle(MonoPrimaryStyle())
                        .padding(Mono.Space.inset)
                        .background(.bar)
                        .disabled(chooser.busy || !chooser.active)
                        .accessibilityIdentifier("workspace.photo.add")
                }
            }
            .navigationTitle("Фотография")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена", role: .cancel, action: chooser.cancel)
                        .accessibilityIdentifier("workspace.photo.cancel")
                }
            }
            .onChange(of: item) { _, selected in
                guard let selected else { return }
                item = nil
                chooser.library { try await selected.loadTransferable(type: WorkspacePhotoImport.self) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                obscured = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                obscured = false
            }
            .fullScreenCover(isPresented: $chooser.showCamera) {
                WorkspaceCamera(receive: chooser.received).ignoresSafeArea()
            }
        }
    }

    private var orientation: Image.Orientation {
        switch chooser.turns {
        case 1: .right
        case 2: .down
        case 3: .left
        default: .up
        }
    }

    private var rotation: LocalizedStringKey {
        switch chooser.turns {
        case 1: "Поворот на 90 градусов"
        case 2: "Поворот на 180 градусов"
        case 3: "Поворот на 270 градусов"
        default: "Без поворота"
        }
    }
}
