import SwiftUI
import UniformTypeIdentifiers

struct PayExport: View {
    let page: PayPage
    @State private var request: Format?
    @State private var document: Document?
    @State private var exporting = false
    @State private var failure = false

    private enum Format: Sendable {
        case csv, pdf
        var type: UTType { self == .csv ? .commaSeparatedText : .pdf }

        @concurrent func prepare(_ page: PayPage) async throws -> Document {
            let report = try page.report()
            let data: Data
            switch self {
            case .csv:
                var output = Data()
                try report.csv { output.append($0) }
                data = output
            case .pdf:
                data = try PayPDF.render(report)
            }
            try Task.checkCancellation()
            return Document(bytes: data, format: self)
        }
    }

    private struct Document: FileDocument {
        static var readableContentTypes: [UTType] { [.commaSeparatedText, .pdf] }
        let bytes: Data
        let format: Format
        init(bytes: Data, format: Format) {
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
            if request != nil {
                HStack {
                    ProgressView("Подготовка отчёта")
                    Spacer()
                    Button("Отмена") { request = nil }.buttonStyle(.borderless)
                }
            } else {
                Menu {
                    Button("Табель и заработок в CSV") { request = .csv }
                    Button("Табель и заработок в PDF") { request = .pdf }
                } label: {
                    Label("Экспорт за период", systemImage: "square.and.arrow.up")
                        .frame(minHeight: Mono.minimumTarget)
                }
                .accessibilityIdentifier("pay.export")
            }
        }
        .task(id: request) {
            guard let format = request else { return }
            do {
                let file = try await format.prepare(page)
                try Task.checkCancellation()
                document = file
                exporting = true
            } catch {
                if !Task.isCancelled { failure = true }
            }
            if !Task.isCancelled { request = nil }
        }
        .fileExporter(isPresented: $exporting, document: document,
                      contentType: document?.format.type ?? .data, defaultFilename: "Worktact") { result in
            if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled { failure = true }
            document = nil
        }
        .onChange(of: page.profile.id) {
            request = nil
            exporting = false
            document = nil
        }
        .alert("Не удалось сохранить отчёт", isPresented: $failure) {
            Button("Закрыть", role: .cancel) {}
        }
    }
}
