import SwiftUI

/// This sheet has no reference to the session, saved records or diagnostics.
/// Keep the draft in memory when iOS deactivates the scene.
struct FeedbackEditor: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var confirming = false
    @FocusState private var typing: Bool
    @ScaledMetric(relativeTo: .body) private var editorHeight: CGFloat = 138

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $draft)
                        .frame(minHeight: editorHeight)
                        .accessibilityLabel("Ваш отзыв")
                        .accessibilityIdentifier("feedback.draft")
                        .autocorrectionDisabled()
                        .focused($typing)
                        .privacySensitive()
                    if !draft.isEmpty && FeedbackMessage(draft) == nil {
                        MonoNotice(.error, "Проверьте текст. Нужны видимые символы, до 2 000 знаков, без управляющих кодов и слишком длинных последовательностей.")
                            .accessibilityIdentifier("feedback.invalid")
                    }
                } header: {
                    Text("Ваш отзыв")
                } footer: {
                    Text("Не указывайте имена, контакты и сведения о работе. Черновик закроется без сохранения при выходе из редактора.")
                }
                if let message = FeedbackMessage(draft) {
                    Section {
                        NavigationLink("Проверить отзыв") { FeedbackReview(message: message) }
                            .accessibilityIdentifier("feedback.review")
                    }
                } else if draft.isEmpty {
                    Section {
                        Text("Введите до 2 000 знаков. Перед отправкой можно проверить текст.")
                            .font(Mono.detail)
                            .foregroundStyle(Mono.muted)
                            .accessibilityIdentifier("feedback.hint")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Написать отзыв")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") {
                        typing = false
                        if draft.isEmpty { dismiss() }
                        else { confirming = true }
                    }
                    .accessibilityIdentifier("feedback.close")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Готово") { typing = false }
                        .accessibilityIdentifier("feedback.done")
                }
            }
            .alert("Удалить черновик отзыва?", isPresented: $confirming) {
                Button("Удалить", role: .destructive) {
                    draft = ""
                    dismiss()
                }
                .accessibilityIdentifier("feedback.discard")
                Button("Продолжить редактирование", role: .cancel) {}
                    .accessibilityIdentifier("feedback.keep")
            }
        }
        .interactiveDismissDisabled(!draft.isEmpty)
        .accessibilityHidden(phase != .active)
        .overlay {
            if phase != .active { Mono.background.ignoresSafeArea() }
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase != .active { typing = false }
        }
    }
}

private struct FeedbackReview: View {
    let message: FeedbackMessage

    var body: some View {
        List {
            Section {
                Text(verbatim: message.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .privacySensitive()
                    .accessibilityIdentifier("feedback.text")
            } header: {
                Text("Ваш отзыв")
            } footer: {
                Text("Будет передан только этот текст. Проверьте его и выберите получателя в меню «Поделиться».")
            }
            ShareLink(item: message.text) {
                Label("Поделиться отзывом", systemImage: "square.and.arrow.up")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: Mono.minimumTarget)
            }
            .accessibilityIdentifier("feedback.message.share")
        }
        .navigationTitle("Проверить отзыв")
        .navigationBarTitleDisplayMode(.inline)
    }
}
