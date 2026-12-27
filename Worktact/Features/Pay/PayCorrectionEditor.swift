import SwiftUI
import UIKit

struct PayCorrectionEditor: View {
    let screen: PayScreen
    let read: PayCorrectionRead?
    let commit: @MainActor (PayEvent) async -> LocalizedStringKey?

    @State private var page: PayPage
    @State private var initial: PayCorrectionDraft
    @State private var draft: PayCorrectionDraft
    @State private var proposedTarget: PayTimeline.Version?
    @State private var confirmSwitch = false
    @State private var review: PayCorrectionReview?
    @State private var consent: PayCorrectionConsent?
    @State private var failure: LocalizedStringKey?
    @State private var request: UUID?

    init(screen: PayScreen, read: PayCorrectionRead? = nil,
         commit: @escaping @MainActor (PayEvent) async -> LocalizedStringKey?) {
        self.screen = screen
        self.read = read
        self.commit = commit
        let page = screen.page
        let problem = screen.diagnosis?.conflicts.first?.version
        let current = page.book.timeline.active.first(where: { $0.id == problem && $0.effective < page.now })
            ?? screen.value?.actual.components.last(where: { $0.version.effective < page.now })?.version
            ?? page.book.timeline.active.last(where: { $0.effective < page.now })
        let value = PayCorrectionDraft(page: page, target: current)
        _page = State(initialValue: page)
        _initial = State(initialValue: value)
        _draft = State(initialValue: value)
    }

    private var conflict: Bool {
        screen.page.revision != page.revision || screen.page.profile != page.profile
            || screen.page.window.period != page.window.period || screen.page.window.currency != page.window.currency
    }

    private var canSave: Bool {
        guard !conflict, request == nil, let review, let consent, draft == review.draft else { return false }
        return consent.authorizes(review)
    }

    var body: some View {
        ScrollViewReader { scroll in
            MonoEditorSheet("Исправление прошлых правил", hasChanges: draft != initial,
                            isValid: canSave, keyboardDone: dismissKeyboard, save: submit) {
                context
                PayCorrectionFields(draft: $draft, scroll: scroll, reference: page.now)
                    .id(draft.id)
                Section("Основание") {
                    MonoField("Причина исправления", text: $draft.reason,
                              issue: draft.reason.isEmpty || draft.reason.hasPayReason ? nil :
                                PayCorrectionIssue.reason.message)
                        .accessibilityIdentifier("pay.correction.reason")
                    Text("Причина и история версий сохранятся. Изменения вступят в силу только после сохранения.")
                        .font(Mono.detail)
                }
                verification
                if let review, review.draft == draft, let binding = Binding($consent) {
                    PayCorrectionDetails(review: review, consent: binding)
                }
            }
            .environment(\.timeZone, TimeZone(identifier: draft.recipe.zone) ?? .gmt)
            .onChange(of: draft) { invalidate() }
            .onChange(of: conflict) { invalidate() }
            .task(id: request) {
                guard let reviewRequest = request, !conflict else { return }
                let submitted = draft
                do {
                    let refreshed = try await latestPage()
                    let checked = try await PayCorrectionReview.prepare(page: refreshed, draft: submitted, read: read)
                    guard !Task.isCancelled, request == reviewRequest, draft == submitted else { return }
                    page = refreshed
                    review = checked
                    consent = PayCorrectionConsent(reviewID: checked.id)
                    request = nil
                } catch {
                    guard !Task.isCancelled, request == reviewRequest, draft == submitted else { return }
                    failure = PayCorrectionCopy.message(error)
                    request = nil
                }
            }
        }
    }

    private var context: some View {
        Section {
            MonoRow(title: Text(verbatim: page.profile.name), symbol: "briefcase",
                    detail: Text(verbatim: draft.recipe.zone))
            MonoWarning("Этот экран меняет расчёт за прошлое время. Для новых ставок на будущее используйте «Правила оплаты».")
            if conflict { MonoWarning(PayEntryCopy.conflict) }
            if page.book.calendars.isEmpty { MonoWarning(PayCorrectionIssue.noPeriods.message) }
            if !page.book.timeline.active.isEmpty {
                Menu {
                    ForEach(page.book.timeline.active.reversed().filter { $0.effective < page.now }) { version in
                        Button { select(version) } label: {
                            Text(verbatim: description(version))
                        }
                    }
                    Button("Указать начало до первой версии") { select(nil) }
                } label: {
                    PayReviewLine("Исправляемая версия") {
                        HStack {
                            if let source = draft.target { Text(verbatim: description(source)) }
                            else { Text("До первой версии") }
                            Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                        }
                    }.frame(minHeight: Mono.minimumTarget)
                }
                .accessibilityIdentifier("pay.correction.version")
                .confirmationDialog("Удалить черновик и сменить версию?", isPresented: $confirmSwitch,
                                    titleVisibility: .visible) {
                    Button("Удалить черновик и выбрать", role: .destructive) { reset(proposedTarget) }
                    Button("Отмена", role: .cancel) { proposedTarget = nil }
                } message: {
                    Text("Изменения в текущем черновике будут потеряны.")
                }
            }
            if let source = draft.target, let zone = TimeZone(identifier: source.zone) {
                PayReviewLine("Начало исправляемой версии") { PayEventText(instant: source.effective, zone: zone) }
                Text("Дата начала, валюта и часовой пояс останутся прежними. Позднейшие версии не изменятся.")
                    .font(Mono.detail)
            }
            if let end = draft.end(in: page.book), let zone = TimeZone(identifier: draft.recipe.zone) {
                PayReviewLine("До следующей версии, не включая её начало") { PayEventText(instant: end, zone: zone) }
            } else {
                Text("Правила продолжат действовать и после текущего периода до начала следующей версии.")
                    .font(Mono.detail)
            }
        }
    }

    private var verification: some View {
        Section("Проверка последствий") {
            if draft.target != nil {
                Toggle("Разобрать конфликты прежних надбавок", isOn: $draft.reviewConflicts)
                    .accessibilityIdentifier("pay.correction.diagnose")
                if draft.reviewConflicts {
                    Text("Если сумма раньше не определялась из-за пересечения доплат, вы увидите названия надбавок и новый расчёт. Другие ошибки блокируют исправление.")
                        .font(Mono.detail)
                }
            }
            if request != nil {
                ProgressView("Сверяем периоды и начисления")
                Button("Остановить проверку") { invalidate() }
            } else {
                Button("Сравнить начисления", systemImage: "arrow.left.arrow.right") {
                    dismissKeyboard()
                    invalidate()
                    request = UUID()
                }
                .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                .accessibilityIdentifier("pay.correction.review")
                .disabled(conflict || page.book.calendars.isEmpty)
            }
            if let failure { MonoWarning(failure) }
        }
    }

    private func description(_ version: PayTimeline.Version) -> String {
        let time = PayEntryDisplay.instant(version.effective, zone: TimeZone(identifier: version.zone) ?? .gmt,
                                           locale: .current)
        return time + " · " + version.rules.currency.code
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func invalidate() {
        request = nil
        review = nil
        consent = nil
        failure = nil
    }

    private func select(_ target: PayTimeline.Version?) {
        guard target != draft.target else { return }
        if draft == initial { reset(target) }
        else { proposedTarget = target; confirmSwitch = true }
    }

    private func reset(_ target: PayTimeline.Version?) {
        let item = PayCorrectionDraft(page: page, target: target)
        initial = item
        draft = item
        invalidate()
    }

    private func latestPage() async throws -> PayPage {
        guard let read, let period = page.window.period, let calendar = page.window.calendar else { return page }
        let clock = try PayPostingTime.clock(calendar.zone)
        guard let day = clock.localDay(containing: period.range.start) else { throw PayCorrectionIssue.stale }
        let query = PayRequest(calendar: calendar.id, day: day, currency: page.window.currency?.code)
        let refreshed = try await read(page.profile.id, query)
        guard refreshed.profile == page.profile, refreshed.revision == page.revision,
              refreshed.book == page.book, refreshed.window.period == period,
              refreshed.window.currency == page.window.currency else { throw PayCorrectionIssue.stale }
        return refreshed
    }

    private func submit() async -> LocalizedStringKey? {
        guard canSave, let review, let consent else { return PayCorrectionIssue.unconfirmed.message }
        do {
            let event = try await review.event(page: page, current: draft, consent: consent, recorded: .now, read: read)
            guard canSave, !Task.isCancelled else { return PayEntryCopy.conflict }
            if let failure = await commit(event) {
                invalidate()
                return failure
            }
            return nil
        } catch {
            invalidate()
            return PayCorrectionCopy.message(error)
        }
    }
}
