import SwiftUI
import UIKit

struct WorkspaceExport: ViewModifier {
    let model: WorkspaceModel
    let owner: UUID
    let gateway: any WorkspaceGateway
    @Binding var pending: UUID?
    @Binding var document: JournalExportFile?
    @State private var candidate: JournalExportFile?
    @State private var tooWide = false

    private var valid: Bool {
        model.profileActive && owner == model.snapshot.profile && owner == model.pages.query.profile &&
            model.sheet == nil && model.section == .journal && model.search == model.filters.text
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: valid) { _, canExport in
                if !canExport { pending = nil; candidate = nil; document = nil }
            }
            .onChange(of: model.pages.request) { _, _ in pending = nil; candidate = nil }
            .onDisappear { pending = nil }
            .task(id: pending) {
                guard let request = pending else { return }
                defer { if pending == request && !Task.isCancelled { pending = nil } }
                let pages = model.pages
                guard valid, pages.request == request, pages.page != nil else { return }
                do {
                    let file = try await JournalExportFile.make(query: pages.query, generation: pages.generation,
                                                              gateway: gateway)
                    try Task.checkCancellation()
                    if valid && pending == request && model.pages.request == request { candidate = file }
                } catch {
                    if !Task.isCancelled && valid && pending == request && model.pages.request == request {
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
            ), presenting: candidate) { file in
                Button("Сохранить CSV") { document = file }
                    .accessibilityIdentifier("workspace.export.ready")
                Button("Отмена", role: .cancel) {}
                    .accessibilityIdentifier("workspace.export.cancel")
            } message: { _ in
                Text("Файл содержит найденные записи, значения полей и идентификаторы вложений. Фотографии в него не входят. Выберите надёжное место для хранения.")
            }
            .sheet(item: $document) { file in
                JournalSavePicker(file: file) { document = nil }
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
