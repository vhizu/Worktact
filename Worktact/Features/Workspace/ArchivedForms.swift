import SwiftUI

struct ArchivedForms: View {
    let model: WorkspaceModel

    var body: some View {
        Section("Шаблоны") {
            if model.snapshot.forms.isEmpty { Text("Шаблонов нет").foregroundStyle(Mono.muted) }
            ArchivedRows(rows: model.snapshot.forms) { template in
                Button {
                    model.open(.template(template, copy: false))
                } label: {
                    ArchivedTemplateLabel(title: model.snapshot.templateTitles.title(template.current),
                                          version: template.current.number, archived: template.archived)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("workspace.archive.form")
            }
        }
    }
}

struct ArchivedFormTemplate: View {
    let template: FormTemplate
    let snapshot: WorkspaceSnapshot
    let reader: ArchivedWorkspaceReader
    let showEntries: @MainActor () -> Void

    var body: some View {
        List {
            Section {
                Button("Записи по шаблону", systemImage: "book.closed", action: showEntries)
                if template.current.number > 1 {
                    NavigationLink {
                        ArchivedVersions(load: {
                            try await ArchivedWorkspaceHistory.forms(for: template, in: snapshot)
                        }, title: { snapshot.templateTitles.title($0) }, number: { $0.number }) { version in
                            ArchivedFormSchema(version: version, titles: snapshot.templateTitles, reader: reader)
                        }
                    } label: {
                        Label("Предыдущие версии", systemImage: "clock.arrow.circlepath")
                    }
                    .accessibilityIdentifier("workspace.archive.form.history")
                }
            }
            ArchivedFormContent(version: template.current, titles: snapshot.templateTitles, reader: reader)
        }
        .navigationTitle("Шаблон")
    }
}

private struct ArchivedFormSchema: View {
    let version: FormVersion
    let titles: WorkspaceTemplateTitles
    let reader: ArchivedWorkspaceReader

    var body: some View {
        List { ArchivedFormContent(version: version, titles: titles, reader: reader) }
            .navigationTitle("Версия формы")
    }
}

/// nil answers means schema inspection. An entry may have zero answers.
/// Never substitute a field's default for a value absent from the stored entry.
struct ArchivedFormContent: View {
    @Environment(\.locale) private var locale
    private let version: FormVersion
    private let titles: WorkspaceTemplateTitles
    private let answers: [UUID: FormValue]?
    private let reader: ArchivedWorkspaceReader

    init(entry: FormEntry, titles: WorkspaceTemplateTitles, reader: ArchivedWorkspaceReader) {
        self.version = entry.version
        self.titles = titles
        self.reader = reader
        answers = Dictionary(uniqueKeysWithValues: entry.answers.map { ($0.fieldID, $0.value) })
    }

    init(version: FormVersion, titles: WorkspaceTemplateTitles, reader: ArchivedWorkspaceReader) {
        self.version = version
        self.titles = titles
        self.reader = reader
        answers = nil
    }

    var body: some View {
        Section("Форма") {
            Text(verbatim: titles.title(version)).font(Mono.action)
            LabeledContent("Версия формы") { Text(version.number, format: .number).foregroundStyle(Mono.muted) }
            if !version.schema.notes.isEmpty { Text(verbatim: version.schema.notes) }
            if answers != nil {
                NavigationLink {
                    ArchivedFormSchema(version: version, titles: titles, reader: reader)
                } label: {
                    Label("Исходный шаблон", systemImage: "list.bullet.rectangle")
                }
            }
        }
        Section("Поля") {
            let labels = version.schema.responseTitles(locale: locale)
            ForEach(version.schema.fields) { field in
                let title = labels[field.id] ?? field.label
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    Text(verbatim: title).font(Mono.action)
                    if let answers {
                        if let value = answers[field.id] {
                            WorkspaceStoredValue(field: field, title: title, value: value, reader: reader)
                        } else {
                            Text("Не указано").foregroundStyle(Mono.muted)
                        }
                    } else {
                        parameters(field, title: title)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Mono.Space.tight)
            }
        }
    }

    @ViewBuilder private func parameters(_ field: FormField, title: String) -> some View {
        let kind = FormControlKind(field.kind)
        Label(kind.title, systemImage: kind.symbol).font(Mono.detail).foregroundStyle(Mono.muted)
        if field.required { Text("Обязательное поле").font(Mono.detail) }
        if !field.hint.isEmpty { Text(verbatim: field.hint).font(Mono.detail) }
        if case .number(let rule) = field.kind {
            FormNumericDetails(rule: rule)
        }
        if case .choice(let choices) = field.kind {
            ForEach(choices) { choice in
                Text(verbatim: "• " + choice.label).font(Mono.detail)
            }
        }
        if let value = field.initial {
            Text("Значение по умолчанию").font(Mono.detail).foregroundStyle(Mono.muted)
            WorkspaceStoredValue(field: field, title: title, value: value, reader: reader)
        }
    }
}

struct WorkspaceStoredValue: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(\.locale) private var locale
    let field: FormField
    let title: String
    let value: FormValue
    let reader: ArchivedWorkspaceReader?
    var photos: FormPhotoAccess? = nil

    var body: some View {
        switch value {
        case .text(let text):
            if text.isEmpty { Text("Пустая строка").foregroundStyle(Mono.muted) }
            else { Text(verbatim: text).textSelection(.enabled) }
        case .number(let number):
            let suffix = unit.isEmpty ? "" : " " + unit
            Text(verbatim: number.display(in: locale) + suffix).monospacedDigit()
        case .flag(let flag):
            if flag { Text("Да") } else { Text("Нет") }
        case .choice(let id):
            if case .choice(let choices) = field.kind, let option = choices.first(where: { $0.id == id }) {
                Text(verbatim: option.label)
            } else {
                MonoWarning("Не удалось загрузить рабочие записи.")
            }
        case .date, .time:
            if let text = WorkspaceFormPreview.clock(value, locale: locale, formats: region.choices) {
                Text(verbatim: text).monospacedDigit()
            }
        case .dateTime(let seconds, let zone):
            if let stamp = FormClockInput(value), stamp.supportsPicker {
                ArchivedInstant(date: stamp.instant, zone: zone)
            } else {
                Text(verbatim: "\(seconds) s (Unix) [\(zone)]")
            }
        case .photo(let id):
            let context = Text(verbatim: title)
            if let reader {
                ArchivedPhotoLink(id: id, reader: reader)
                    .accessibilityLabel(Text("Прикреплённая фотография — \(context)"))
            } else {
                FormPhotoPreview(id: id, preview: photos?.preview, thumbnail: photos?.thumbnail,
                                 height: 160, context: context)
            }
        }
    }

    private var unit: String {
        if case .number(let rule) = field.kind { return rule.unit }
        return ""
    }
}

struct ArchivedVersions<Version: Identifiable & Sendable, Detail: View>: View {
    let load: @MainActor () async throws -> [Version]
    let title: (Version) -> String
    let number: (Version) -> Int
    let detail: @MainActor (Version) -> Detail
    @State private var versions: [Version]?
    @State private var failed = false
    @State private var retry = UUID()

    var body: some View {
        List {
            if let versions {
                if versions.isEmpty { Text("Предыдущие версии недоступны.").foregroundStyle(Mono.muted) }
                ArchivedRows(rows: versions) { version in
                    NavigationLink {
                        detail(version)
                    } label: {
                        ArchivedTemplateLabel(title: title(version), version: number(version), archived: false)
                    }
                }
            } else if failed {
                MonoWarning("Не удалось загрузить рабочие записи.")
                Button("Повторить загрузку") { retry = UUID() }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Предыдущие версии")
        .task(id: retry) {
            guard versions == nil else { return }
            failed = false
            do {
                let loaded = try await load()
                try Task.checkCancellation()
                versions = loaded
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
