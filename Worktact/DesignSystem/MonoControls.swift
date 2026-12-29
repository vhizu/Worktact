import SwiftUI
import UIKit

/// Critical values use the primary foreground even when a Form would
/// render secondary content in a lighter gray. Retain the native adaptive
/// label and value layout, including its accessibility relationship.
struct MonoValueLine<Content: View>: View {
    private let label: LocalizedStringKey
    private let content: Content

    init(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    init(_ label: LocalizedStringKey, value: String) where Content == Text {
        self.label = label
        content = Text(verbatim: value)
    }

    var body: some View {
        LabeledContent(label) {
            content
                .monospacedDigit()
                .foregroundStyle(Mono.ink)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Give the title the full row width when a leading symbol would break
/// a single word across multiple lines in an accessibility size.
struct MonoActionLabelStyle: LabelStyle {
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
        if typeSize.isAccessibilitySize {
            configuration.title
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}

/// A wrapping caption and its switch share a binding. The visible caption
/// responds to touch, while VoiceOver encounters only the named native switch.
/// This keeps the activation point on the switch even with a multi-line title.
struct MonoSwitchRow: View {
    let title: Text
    var detail: Text? = nil
    var spokenTitle: Text? = nil
    let id: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: Mono.Space.small) {
            Button {
                isOn.toggle()
            } label: {
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    title
                    if let detail { detail.font(Mono.detail.weight(.semibold)) }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)

            Toggle(isOn: $isOn) { spokenTitle ?? title }
                .labelsHidden()
                .fixedSize()
                .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                .accessibilityLabel(spokenTitle ?? title)
                .accessibilityIdentifier(id)
        }
    }
}

struct MonoPrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    enum Emphasis {
        case primary, secondary
    }

    private let emphasis: Emphasis
    private let minimumHeight: CGFloat

    init(emphasis: Emphasis = .primary, minimumHeight: CGFloat = Mono.minimumTarget) {
        self.emphasis = emphasis
        self.minimumHeight = max(Mono.minimumTarget, minimumHeight)
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Mono.controlRadius, style: .continuous)
        let destructive = configuration.role == .destructive
        let filled = emphasis == .primary && !destructive
        let inverse: Color = scheme == .dark ? .black : .white
        let ink = destructive ? Mono.Status.error.color(in: scheme) : Mono.ink
        return configuration.label
            .font(Mono.action)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Mono.Space.inset)
            .padding(.vertical, Mono.Space.row)
            .frame(minWidth: Mono.minimumTarget, maxWidth: .infinity, minHeight: minimumHeight)
            .foregroundStyle(filled ? inverse : ink)
            .background(filled ? Mono.ink : Mono.surface, in: shape)
            .overlay {
                if !filled {
                    shape.strokeBorder(ink.opacity(contrast == .increased ? 1 : 0.42))
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.5)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct MonoField: View {
    private let label: LocalizedStringKey
    @Binding private var text: String
    private let issue: LocalizedStringKey?
    private let inputID: String?
    private let lines: ClosedRange<Int>

    init(_ label: LocalizedStringKey, text: Binding<String>, issue: LocalizedStringKey? = nil,
         inputID: String? = nil, lines: ClosedRange<Int> = 1...5) {
        self.label = label
        _text = text
        self.issue = issue
        self.inputID = inputID
        self.lines = lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            Text(label)
                .font(Mono.detail)
                .foregroundStyle(Mono.muted)
                .accessibilityHidden(true)
            let field = TextField("", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(lines)
                .overlay { MonoFieldBorder() }
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityLabel(Text(label))
            if let inputID { field.accessibilityIdentifier(inputID) }
            else { field }
            if let issue {
                MonoNotice(.error, issue)
            }
        }
    }
}

struct MonoFieldBorder: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(Mono.ink.opacity(contrast == .increased ? 0.9 : 0.58))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Reserve a full row above the keyboard. A floating accessory can cover
/// the next text field even when the first responder itself is visible.
struct EditorKeyboardBar: ViewModifier {
    let done: (() -> Void)?
    @State private var visible = false

    @ViewBuilder func body(content: Content) -> some View {
        if let done {
            content
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if visible {
                        HStack {
                            Spacer()
                            Button(action: done) {
                                Text("Готово")
                                    .font(Mono.action)
                                    .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(Text("Скрыть клавиатуру"))
                            .accessibilityIdentifier("editor.keyboard.done")
                        }
                        .padding(.horizontal, Mono.Space.inset)
                        .background(Mono.surface)
                        .overlay(alignment: .top) { Divider() }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    visible = true
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                    visible = false
                }
        } else {
            content
        }
    }
}

/// One signal per submission, including nested sheets. A save callback may
/// offer a named retry for that failure only. Never retain a stale draft
/// closure or share the user's confirmation with a different editor.
@MainActor final class MonoEditorAttempt {
    @TaskLocal static var current: MonoEditorAttempt?
    let retrying: Bool
    var retryTitle: LocalizedStringKey?

    init(retrying: Bool) { self.retrying = retrying }
}

/// Keep the destructive role and render it against an opaque surface instead
/// of letting a translucent action menu blend with the editor underneath.
struct MonoExitReview: ViewModifier {
    private enum Decision { case save, discard }
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var presented: Bool
    let title: LocalizedStringKey
    let canSave: Bool
    var previewOnly = false
    var saveTitle: LocalizedStringKey = "Сохранить"
    var issue: LocalizedStringKey? = nil
    let save: @MainActor () -> Void
    let discard: @MainActor () -> Void
    @State private var decision: Decision? = nil

    func body(content: Content) -> some View {
        content.sheet(isPresented: $presented, onDismiss: resolve) {
            ScrollView {
                VStack(spacing: Mono.Space.row) {
                    Text(title)
                        .font(Mono.heading)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    // Async preview validation can change while the sheet
                    // is open. Never move a destructive action under a finger.
                    if !previewOnly {
                        if !canSave, let issue {
                            Text(issue)
                                .font(.body)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("editor.exit.issue")
                        }
                        Button(saveTitle) { choose(.save) }
                            .buttonStyle(MonoPrimaryStyle(minimumHeight: 52))
                            .disabled(!canSave)
                            .accessibilityIdentifier("editor.exit.save")
                    }
                    Button("Продолжить редактирование", role: .cancel) { presented = false }
                        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary, minimumHeight: 52))
                    Button("Не сохранять", role: .destructive) { choose(.discard) }
                        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary, minimumHeight: 52))
                }
                .padding(Mono.Space.section)
            }
            .scrollBounceBehavior(.basedOnSize)
            .presentationBackground(Mono.background)
            .presentationDragIndicator(.visible)
            .presentationDetents(typeSize >= .xxLarge ? [.large] : [.medium, .large])
        }
    }

    private func choose(_ next: Decision) {
        guard presented, decision == nil else { return }
        decision = next
        presented = false
    }

    private func resolve() {
        // A swipe or Cancel never authorizes a save or an editor dismissal.
        // Wait for dismissal before presenting a review or a save error.
        let selected = decision
        decision = nil
        switch selected {
        case .save: if !previewOnly && canSave { save() }
        case .discard: discard()
        case nil: break
        }
    }
}

/// The caller owns an isolated draft. A non-nil message keeps the sheet open on failure.
struct MonoEditorSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirmingExit = false
    @State private var saving = false
    @State private var failure: LocalizedStringKey?
    @State private var retryTitle: LocalizedStringKey?
    @State private var showingFailure = false
    private let title: LocalizedStringKey
    private let hasChanges: Bool
    private let isValid: Bool
    private let previewOnly: Bool
    private let exitIssue: LocalizedStringKey?
    // A child sheet and its presenter can coexist in the accessibility tree.
    private let actionID: String
    private let ordering: Binding<EditMode>?
    private let keyboardDone: (() -> Void)?
    private let save: @MainActor () async -> LocalizedStringKey?
    private let content: Content

    init(
        _ title: LocalizedStringKey,
        hasChanges: Bool,
        isValid: Bool,
        previewOnly: Bool = false,
        exitIssue: LocalizedStringKey? = nil,
        actionID: String = "editor",
        ordering: Binding<EditMode>? = nil,
        keyboardDone: (() -> Void)? = nil,
        save: @escaping @MainActor () async -> LocalizedStringKey?,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.hasChanges = hasChanges
        self.isValid = isValid
        self.previewOnly = previewOnly
        self.exitIssue = exitIssue
        self.actionID = actionID
        self.ordering = ordering
        self.keyboardDone = keyboardDone
        self.save = save
        self.content = content()
    }

    private var exitTitle: LocalizedStringKey {
        previewOnly ? "Закрыть пробный редактор и удалить введённые данные?" : "Несохранённые изменения"
    }

    var body: some View {
        NavigationStack {
            Form {
                if typeSize.isAccessibilitySize {
                    Text(title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Color.clear)
                }
                content
            }
            // Bind the native move handles inside the navigation container.
            .transformEnvironment(\.editMode) { [ordering] mode in
                if let ordering { mode = ordering }
            }
            .disabled(saving)
            .scrollDismissesKeyboard(.interactively)
            .modifier(EditorKeyboardBar(done: keyboardDone))
            .navigationTitle(typeSize.isAccessibilitySize ? Text(verbatim: "") : Text(title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Mono.background, for: .navigationBar)
            .toolbarBackground(typeSize.isAccessibilitySize ? .visible : .automatic, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        if hasChanges {
                            // Make room for the full set of choices at larger text sizes.
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                            to: nil, from: nil, for: nil)
                            confirmingExit = true
                        } else {
                            dismiss()
                        }
                    } label: {
                        Label("Отмена", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityIdentifier(actionID + ".cancel")
                    .disabled(saving)
                }
                if !previewOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        if saving {
                            ProgressView()
                        } else {
                            Button(action: commit) {
                                Label("Сохранить", systemImage: "checkmark")
                                    .labelStyle(.iconOnly)
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .accessibilityIdentifier(actionID + ".save")
                            .disabled(!isValid || !hasChanges)
                        }
                    }
                }
            }
            .modifier(MonoExitReview(presented: $confirmingExit, title: exitTitle,
                                     canSave: isValid && hasChanges && !previewOnly && !saving,
                                     previewOnly: previewOnly, issue: exitIssue,
                                     save: commit, discard: { dismiss() }))
            .alert("Ошибка", isPresented: $showingFailure, presenting: failure) { _ in
                if let retryTitle {
                    Button(retryTitle) {
                        showingFailure = false
                        submit(retrying: true)
                    }
                    .accessibilityIdentifier(actionID + ".retry")
                }
                Button("Продолжить редактирование", role: .cancel) { showingFailure = false }
            } message: { message in
                Text(message)
            }
        }
        .interactiveDismissDisabled(hasChanges || saving)
    }

    private func commit() { submit(retrying: false) }

    private func submit(retrying: Bool) {
        guard !previewOnly, isValid, hasChanges, !saving else { return }
        saving = true
        failure = nil
        retryTitle = nil
        Task { @MainActor in
            let attempt = MonoEditorAttempt(retrying: retrying)
            failure = await MonoEditorAttempt.$current.withValue(attempt) { await save() }
            retryTitle = attempt.retryTitle
            saving = false
            if failure == nil {
                dismiss()
            } else {
                showingFailure = true
            }
        }
    }
}
