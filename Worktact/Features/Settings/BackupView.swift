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
    @Environment(\.regionalDisplay) private var region
    @Environment(\.timeZone) private var zone
    @Environment(Session.self) private var session
    @State private var reviewingExport = false

    var body: some View {
        List {
            Section {
                Button("Экспортировать копию") { reviewingExport = true }
                    .accessibilityIdentifier("backup.export")
                    .alert("Экспортировать файл без шифрования?", isPresented: $reviewingExport) {
                        Button("Выбрать место") { Task { await session.prepareExport() } }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text("В файл войдут все профили, финансы, рабочие записи и фото, даже из отключённых разделов.")
                    }
                Button("Восстановить копию") { session.importing = true }
            } footer: {
                VStack(alignment: .leading, spacing: Mono.Space.small) {
                    Text("В файл войдут все профили, финансы, рабочие записи и фото, даже из отключённых разделов.")
                    Text("Копия не зашифрована. В неё входят также настройки, график, смены и перерывы.")
                    Text("Сохраните копию в надёжном месте вне приложения. При удалении приложения локальные копии могут исчезнуть.")
                }
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                if session.backupListUnavailable {
                    MonoWarning("Список копий недоступен. Повторите проверку.")
                } else if session.backupIssue {
                    MonoWarning("Не удалось обновить локальные копии")
                }
                if session.refreshingCopies {
                    ProgressView("Проверяем локальные копии")
                } else if session.backupIssue {
                    Button("Повторить") { Task { await session.refreshCopies() } }
                        .accessibilityIdentifier("backup.retry")
                }
                ForEach(session.localCopies) { copy in
                    Button { Task { await session.inspect(copy) } } label: {
                        VStack(alignment: .leading, spacing: Mono.Space.small) {
                            MonoRow(title: copy.kind == .safety ? Text("Защитная копия") : Text("Автоматическая копия"),
                                    symbol: "clock.arrow.circlepath",
                                    detail: region.choices.order == .system
                                        ? Text(copy.created, format: .dateTime.day().month().year().hour().minute(.twoDigits).second(.twoDigits))
                                        : Text(verbatim: region.date(copy.created, zone: zone, time: .standard)))
                            if session.rejectedCopies.contains(copy.id) {
                                Text("Копия не прошла проверку")
                                    .font(Mono.detail)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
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
                if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                    session.failure = "Не удалось записать копию"
                }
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
