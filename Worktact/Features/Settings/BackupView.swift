import SwiftUI
import UniformTypeIdentifiers

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw StoreFailure.invalid }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BackupView: View {
    @Environment(Session.self) private var session
    var body: some View {
        List {
            Section {
                Button("Экспортировать копию") { Task { await session.prepareExport() } }
                Button("Восстановить копию") { session.importing = true }
            } footer: {
                Text("В копии без шифрования хранятся профили, настройки, график, смены и перерывы. Сохраните её в надёжном месте вне приложения. При удалении приложения локальные копии могут исчезнуть.")
            }
            Section {
                if session.backupIssue {
                    MonoWarning("Не удалось обновить локальные копии")
                    Button("Повторить") { Task { await session.refreshCopies() } }
                }
                ForEach(session.localCopies) { copy in
                    Button { Task { await session.inspect(copy) } } label: {
                        MonoRow(title: copy.kind == .safety ? Text("Защитная копия") : Text("Автоматическая копия"),
                                symbol: "clock.arrow.circlepath",
                                detail: Text(copy.created, format: .dateTime.day().month().year().hour().minute(.twoDigits).second(.twoDigits)))
                    }
                }
            } header: {
                Text("На этом iPhone")
            } footer: {
                Text("Приложение сохраняет до семи ежедневных копий при открытии. Защитные копии перед восстановлением хранятся отдельно. Выберите копию для проверки.")
            }
        }
        .navigationTitle("Резервные копии")
        .task { await session.refreshCopies() }
    }
}

struct BackupActions: ViewModifier {
    @Bindable var session: Session
    func body(content: Content) -> some View {
        content
            .fileExporter(isPresented: $session.exporting, document: session.exportFile, contentType: .data,
                          defaultFilename: "Worktact.worktact") { result in
                if case .failure = result { session.failure = "Не удалось записать копию" }
                session.exportFile = nil
            }
            .fileImporter(isPresented: $session.importing, allowedContentTypes: [.data]) { result in
                switch result {
                case .success(let url): Task { await session.inspect(url) }
                case .failure: session.failure = "Не удалось открыть файл"
                }
            }
            .confirmationDialog("Заменить локальные данные?", isPresented: Binding(
                get: { session.incoming != nil }, set: { if !$0 { session.incoming = nil } }
            ), titleVisibility: .visible, presenting: session.incoming) { snapshot in
                Button("Восстановить", role: .destructive) { Task { await session.restore(snapshot) } }
                Button("Отмена", role: .cancel) {}
            } message: { snapshot in
                let counts = snapshot.report.tracking
                Text("Профили — \(snapshot.report.state.profiles.count), версии графика — \(counts.rules), смены — \(counts.shifts), перерывы — \(counts.breaks), финансовые операции — \(counts.payDecisions), версии рабочих записей — \(counts.workspaceRevisions), фото — \(counts.photos). Текущие данные будут заменены. Сначала будет создана защитная копия.")
            }
    }
}
