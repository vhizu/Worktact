import SwiftUI
import UniformTypeIdentifiers

struct PayExport: View {
    let page: PayPage
    let currentRead: @MainActor () -> UUID?
    @State private var preparation = PayExportPreparation()
    @State private var document: Document?
    @State private var exporting = false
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

    var body: some View {
        Group {
            if preparation.pending != nil {
                HStack {
                    ProgressView("Подготовка отчёта")
                    Spacer()
                    Button("Отмена") { preparation.cancel() }.buttonStyle(.borderless)
                }
            } else {
                Menu {
                    Button("Табель и заработок в CSV") { start(.csv) }
                    Button("Табель и заработок в PDF") { start(.pdf) }
                } label: {
                    Label("Экспорт за период", systemImage: "square.and.arrow.up")
                        .frame(minHeight: Mono.minimumTarget)
                }
                .accessibilityIdentifier("pay.export")
            }
        }
        .task(id: preparation.pending) { [request = preparation.pending] in
            guard let request, request == preparation.pending, !Task.isCancelled else { return }
            guard currentRead() == request.readID else { preparation.cancel(); return }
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

    private func start(_ format: PayExportPreparation.Format) {
        guard !exporting, currentRead() == page.readID else { return }
        preparation.start(format, page: page)
    }
}
