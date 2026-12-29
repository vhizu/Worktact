import SwiftUI
import UniformTypeIdentifiers

/// Keep the task and file presenter on the screen. Scrolling a lazy
/// list row out of view must not cancel an export or dismiss the picker.
struct PayExport: ViewModifier {
    let page: PayPage?
    let currentRead: @MainActor () -> UUID?
    @Binding var preparation: PayExportPreparation
    @State private var document: Document?
    @Binding var exporting: Bool
    @State private var failure = false

    @concurrent private static func prepare(_ page: PayPage, format: PayExportPreparation.Format) async throws -> Document {
        try Task.checkCancellation()
        let report = try page.report()
        let data: Data
        switch format {
        case .csv:
            var output = Data()
            try report.csv { output.append($0) }
            data = output
        case .pdf:
            data = try PayPDF.render(report)
        }
        try Task.checkCancellation()
        return Document(bytes: data, format: format)
    }

    private struct Document: FileDocument {
        static var readableContentTypes: [UTType] { [.commaSeparatedText, .pdf] }
        let bytes: Data
        let format: PayExportPreparation.Format
        var type: UTType { format == .csv ? .commaSeparatedText : .pdf }
        init(bytes: Data, format: PayExportPreparation.Format) {
            self.bytes = bytes
            self.format = format
        }
        init(configuration: ReadConfiguration) throws {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
            FileWrapper(regularFileWithContents: bytes)
        }
    }

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if preparation.pending != nil {
                VStack(spacing: 6) {
                    ProgressView("Подготовка отчёта")
                        .fixedSize(horizontal: false, vertical: true)
                    Button(role: .cancel) { preparation.cancel() } label: {
                        Text("Отмена")
                            .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("pay.export.cancel")
                }
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
            }
        }
        .onChange(of: currentRead()) { _, newRead in
            if let request = preparation.pending, request.readID != newRead { preparation.cancel() }
        }
        .task(id: preparation.pending) { [request = preparation.pending] in
            guard let request, request == preparation.pending else { return }
            // A cancelled renderer may finish after a newer request. Release
            // only our own progress, including cancellation before startup.
            defer { if preparation.pending == request { preparation.cancel() } }
            guard !Task.isCancelled, let page, page.readID == request.readID,
                  currentRead() == request.readID else { return }
            do {
                let file = try await Self.prepare(page, format: request.format)
                try Task.checkCancellation()
                guard preparation.finish(request, currentRead: currentRead()) else { return }
                document = file
                exporting = true
            } catch {
                guard !Task.isCancelled, preparation.finish(request, currentRead: currentRead()) else { return }
                failure = true
            }
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentType: document?.type ?? .data, defaultFilename: "Worktact") { result in
            if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled { failure = true }
            document = nil
        }
        .onDisappear {
            // A system file picker may itself cover the source view.
            // Cancel the render without discarding a file already handed over.
            preparation.cancel()
        }
        .onChange(of: exporting) { _, shown in
            if !shown { document = nil }
        }
        .alert("Не удалось сохранить отчёт", isPresented: $failure) {
            Button("Закрыть", role: .cancel) {}
        }
    }
}
