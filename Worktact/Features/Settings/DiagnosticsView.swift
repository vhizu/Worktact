import SwiftUI

struct DiagnosticsView: View {
    @Environment(Session.self) private var session

    var body: some View {
        let info = Diagnostics(release: .current, backupIssue: session.backupIssue)
        List {
            Section {
                Text(verbatim: info.report)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
            } header: {
                Text("Содержимое отчёта")
            } footer: {
                Text("Только версия, номер сборки, схема базы и состояние резервного копирования. Передача начнётся после выбора получателя.")
            }
            ShareLink(item: info.report) {
                Label("Поделиться отчётом", systemImage: "square.and.arrow.up")
                    .frame(minHeight: 44)
            }
        }
        .navigationTitle("Диагностика")
    }
}
