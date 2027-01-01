import SwiftUI

struct ArchivedRecord: View {
    @Environment(\.profileLabels) private var profileLabels
    let record: JournalRecord
    let snapshot: WorkspaceSnapshot
    let reader: ArchivedWorkspaceReader

    var body: some View {
        let draft = record.draft
        List {
            Section {
                if !draft.title.isEmpty { Text(verbatim: draft.title).font(Mono.action) }
                ArchivedInstant(date: draft.occurred, zone: draft.zone)
                if !draft.text.isEmpty { Text(verbatim: draft.text).textSelection(.enabled) }
            }
            Section {
                LabeledContent("Профиль") { Text(verbatim: profileLabels[snapshot.profile] ?? snapshot.profileName).foregroundStyle(Mono.muted) }
                if let shift = draft.shift {
                    LabeledContent("Смена") {
                        WorkspaceShiftLabel(snapshot: snapshot, id: shift)
                    }
                } else {
                    Text("Вне смены")
                }
                if let category = draft.category {
                    LabeledContent("Категория") { Text(verbatim: category.title).foregroundStyle(Mono.muted) }
                }
                if let object = draft.object {
                    LabeledContent("Объект") {
                        Text(verbatim: object.reference?.caption ?? object.title).foregroundStyle(Mono.muted)
                    }
                    if let reference = object.reference {
                        LabeledContent("Идентификатор") {
                            Text(verbatim: reference.id.uuidString)
                                .font(Mono.detail).foregroundStyle(Mono.muted).textSelection(.enabled)
                        }
                    }
                    if case .free = object { Text("Свободный ввод").font(Mono.detail).foregroundStyle(Mono.muted) }
                }
            }
            if let downtime = draft.downtime {
                Section("Простой") {
                    LabeledContent("Начало") { ArchivedInstant(date: downtime.start, zone: draft.zone) }
                    LabeledContent("Окончание") { ArchivedInstant(date: downtime.end, zone: draft.zone) }
                    LabeledContent("Длительность") {
                        Text(Duration.seconds(downtime.seconds),
                             format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
                            .foregroundStyle(Mono.muted)
                    }
                }
            }
            ArchivedFiles(files: draft.files, reader: reader)
            if let entry = draft.form {
                ArchivedFormContent(entry: entry, titles: snapshot.templateTitles, reader: reader)
            }
            Section {
                LabeledContent("Версия записи") {
                    Text(record.revision, format: .number).foregroundStyle(Mono.muted)
                }
                LabeledContent("Создано") { ArchivedInstant(date: record.created, zone: draft.zone) }
                LabeledContent("Изменено") { ArchivedInstant(date: record.modified, zone: draft.zone) }
            }
        }
        .navigationTitle("Запись")
        .accessibilityIdentifier("workspace.archive.record")
    }
}

struct ArchivedInstant: View {
    let date: Date
    let zone: String

    var body: some View {
        if let original = TimeZone(identifier: zone) {
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                RegionalDateText(date, format: .dateTime.day().month(.abbreviated).year().hour().minute(.twoDigits).second(.twoDigits),
                                 time: .standard)
                    .environment(\.timeZone, original)
                    .foregroundStyle(Color.primary)
                Text(verbatim: "\(zone) · \(WorkspaceFormPreview.offset(original, at: date))")
                    .font(Mono.detail).foregroundStyle(Mono.muted)
            }
        } else {
            Text(verbatim: "\(date.timeIntervalSince1970) [\(zone)]").foregroundStyle(Color.primary)
        }
    }

}

struct ArchivedCatalog: View {
    @Environment(\.dismiss) private var dismiss
    let snapshot: WorkspaceSnapshot
    let reader: ArchivedWorkspaceReader
    let showHistory: @MainActor (JournalItem) -> Void

    var body: some View {
        let labels = JournalChoices(snapshot.catalog)
        NavigationStack {
            List {
                if snapshot.catalog.isEmpty { Text("Справочник пуст.").foregroundStyle(Mono.muted) }
                ArchivedRows(rows: snapshot.catalog) { item in
                    NavigationLink {
                        List {
                            Section {
                                Text(verbatim: item.detail.title).font(Mono.action)
                                if let code = item.detail.assetCode {
                                    LabeledContent("Инвентарный код") {
                                        Text(verbatim: code).foregroundStyle(Mono.muted).textSelection(.enabled)
                                    }
                                }
                                LabeledContent("Идентификатор") {
                                    Text(verbatim: item.id.uuidString)
                                        .font(Mono.detail).foregroundStyle(Mono.muted).textSelection(.enabled)
                                }
                                if item.archived { Label("В архиве", systemImage: "archivebox") }
                                if let group = item.detail.group {
                                    LabeledContent("Группа объекта") {
                                        Text(verbatim: group).foregroundStyle(Mono.muted)
                                    }
                                }
                                if !item.detail.notes.isEmpty {
                                    Text(verbatim: item.detail.notes).textSelection(.enabled)
                                }
                                LabeledContent("Версия") {
                                    Text(item.revision, format: .number).foregroundStyle(Mono.muted)
                                }
                                Button("Связанные записи", systemImage: "book.closed") { showHistory(item) }
                            }
                            ArchivedFiles(files: item.detail.files, reader: reader)
                        }
                        .navigationTitle(item.kind == .object ? Text("Объект") : Text("Категория"))
                    } label: {
                        VStack(alignment: .leading, spacing: Mono.Space.tight) {
                            MonoRow(title: Text(verbatim: labels.title(item.reference)),
                                    symbol: item.kind == .object ? "shippingbox" : "tag",
                                    detail: item.kind == .object ? Text("Объект") : Text("Категория"))
                            if item.archived {
                                Label("В архиве", systemImage: "archivebox").font(Mono.detail).foregroundStyle(Mono.muted)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Объекты и категории")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .privacySensitive()
    }
}

private struct ArchivedFiles: View {
    let files: [UUID]
    let reader: ArchivedWorkspaceReader

    var body: some View {
        if !files.isEmpty {
            Section("Фотографии") {
                ForEach(files.indices, id: \.self) { index in
                    ArchivedPhotoLink(id: files[index], reader: reader, number: index + 1)
                }
            }
        }
    }
}

struct ArchivedPhotoLink: View {
    let id: UUID
    let reader: ArchivedWorkspaceReader
    var number: Int?

    var body: some View {
        NavigationLink {
            ArchivedPhoto(id: id, reader: reader).id(id)
        } label: {
            HStack {
                Label("Фотография", systemImage: "photo")
                if let number { Text(number, format: .number) }
            }
            .frame(minHeight: Mono.minimumTarget)
        }
        .accessibilityIdentifier("workspace.archive.photo")
    }
}

private struct ArchivedPhoto: View {
    @Environment(\.scenePhase) private var phase
    let id: UUID
    let reader: ArchivedWorkspaceReader
    @State private var image: CGImage?
    @State private var zoom = false
    @State private var failed = false
    @State private var retry = UUID()

    var body: some View {
        Group {
            if phase != .active {
                Color.clear
            } else if let image {
                GeometryReader { region in
                    let factor: CGFloat = zoom ? 3 : 1
                    let scale = min(region.size.width / CGFloat(image.width), region.size.height / CGFloat(image.height))
                    ScrollView([.horizontal, .vertical]) {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .frame(width: CGFloat(image.width) * scale * factor,
                                   height: CGFloat(image.height) * scale * factor)
                            .frame(minWidth: region.size.width, minHeight: region.size.height)
                            .accessibilityLabel("Прикреплённая фотография")
                    }
                    .defaultScrollAnchor(.center)
                }
            } else if failed {
                VStack {
                    MonoWarning("Не удалось открыть фотографию.")
                    Button("Повторить загрузку") { retry = UUID() }
                        .frame(minHeight: Mono.minimumTarget)
                }
                .padding()
            } else {
                ProgressView()
            }
        }
        .toolbar {
            if image != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { zoom.toggle() } label: {
                        if zoom { Label("Уменьшить", systemImage: "minus.magnifyingglass") }
                        else { Label("Увеличить", systemImage: "plus.magnifyingglass") }
                    }
                }
            }
        }
        .navigationTitle("Фотография")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .task(id: phase == .active ? retry : nil) {
            image = nil
            failed = false
            guard phase == .active else { return }
            do {
                let data = try await reader.photo(id)
                let result = try await WorkspaceJPEG.prepare(data)
                try Task.checkCancellation()
                image = result
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear { image = nil }
    }
}
