import SwiftUI
import UIKit

struct WorkspaceExport: ViewModifier {
    @Environment(\.workspaceExportRead) private var exportRead
    let model: WorkspaceModel
    let owner: UUID
    let gateway: any WorkspaceGateway
    @Binding var document: JournalExportFile?
    private struct Candidate {
        let request: UUID
        let file: JournalExportFile
    }
    @State private var candidate: Candidate?
    @State private var tooWide = false

    private func cancelPreparation() {
        if let stage = model.journalExport { model.cancelExport(stage) }
        candidate = nil
        tooWide = false
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: owner) { _, _ in cancelPreparation(); document = nil }
            .onChange(of: exportRead()) { _, source in model.refreshExport(source) }
            .onChange(of: model.profileActive) { _, active in
                if !active { cancelPreparation(); document = nil }
            }
            .onChange(of: model.journalExport) { _, stage in
                if let candidate, stage != .reviewing(candidate.request) { self.candidate = nil }
            }
            .onChange(of: candidate?.request) { old, current in
                // Also release an interrupted alert without a button callback.
                if let old, old != current { model.cancelExport(.reviewing(old)) }
            }
            .onDisappear { cancelPreparation() }
            .task(id: model.preparingExport) { [request = model.preparingExport] in
                guard let request, model.preparingExport == request else { return }
                defer { model.cancelExport(.preparing(request)) }
                let pages = model.pages
                guard !Task.isCancelled, model.canExportJournal(exportRead()), owner == pages.query.profile else { return }
                do {
                    let file = try await JournalExportFile.make(query: pages.query, generation: pages.generation,
                                                              gateway: gateway)
                    try Task.checkCancellation()
                    if model.reviewExport(request, source: exportRead()) {
                        candidate = Candidate(request: request, file: file)
                    }
                } catch {
                    if !Task.isCancelled && model.preparingExport == request && model.canExportJournal(exportRead()) {
                        if case StoreFailure.tooLarge = error { tooWide = true }
                        else { model.notice = WorkspaceProblem.explain(error) }
                    }
                }
            }
            .alert("Слишком много данных в заголовке CSV", isPresented: $tooWide) {
                Button("Закрыть", role: .cancel) {}
            } message: {
                Text("Сузьте период или выберите один шаблон в фильтрах. Если ошибка повторится, проверьте длину названий и число полей.")
            }
            .alert("Экспорт журнала", isPresented: Binding(
                get: { candidate != nil }, set: { if !$0 { candidate = nil } }
            ), presenting: candidate) { review in
                Button("Сохранить CSV") {
                    if model.approveExport(review.request, source: exportRead()) { document = review.file }
                }
                .accessibilityIdentifier("workspace.export.ready")
                Button("Отмена", role: .cancel) { model.cancelExport(.reviewing(review.request)) }
                    .accessibilityIdentifier("workspace.export.cancel")
            } message: { _ in
                Text("Файл содержит найденные записи, значения полей и идентификаторы вложений. Фотографии в него не входят. Выберите надёжное место для хранения.")
            }
            .sheet(item: $document) { file in
                JournalSavePicker(file: file) {
                    if document?.id == file.id { document = nil }
                }
            }
    }
}

/// Exists only for the duration of the user-initiated system copy. No media
/// or user-entered text appears in the name or in the temporary directory.
final class JournalExportFile: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    private let directory: URL

    private init() throws {
        let directory = URL.temporaryDirectory.appending(path: "Journal-\(id.uuidString)", directoryHint: .isDirectory)
        self.directory = directory
        self.url = directory.appending(path: "Worktact-Journal.csv")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.protectionKey: FileProtectionType.complete])
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    @concurrent static func make(query: JournalQuery, generation: Int,
                                  gateway: any WorkspaceGateway) async throws -> JournalExportFile {
        try Task.checkCancellation()
        let file = try JournalExportFile()
        try Data().write(to: file.url, options: [.withoutOverwriting, .completeFileProtection])
        let handle = try FileHandle(forWritingTo: file.url)
        do {
            try await JournalCSV.export(query: query, generation: generation, gateway: gateway) { bytes in
                try handle.write(contentsOf: bytes)
            }
            try handle.synchronize()
            try handle.close()
            try Task.checkCancellation()
            return file
        } catch {
            try? handle.close()
            throw error
        }
    }
}

struct JournalSavePicker: UIViewControllerRepresentable {
    let file: JournalExportFile
    let dismiss: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let owner: JournalSavePicker
        init(_ owner: JournalSavePicker) { self.owner = owner }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { owner.dismiss() }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            owner.dismiss()
        }
    }
}
