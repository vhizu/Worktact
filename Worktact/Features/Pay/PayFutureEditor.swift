import SwiftUI
import UIKit

struct PayFutureList: View {
    @Environment(\.regionalDisplay) private var region
    let versions: [PayTimeline.Version]
    let edit: (PayTimeline.Version) -> Void
    let withdraw: (PayTimeline.Version) -> Void
    @State private var expanded = false

    var body: some View {
        if !versions.isEmpty {
            Section {
                Button { expanded.toggle() } label: {
                    HStack {
                        Label("Запланированные правила", systemImage: "calendar.badge.clock")
                        Spacer()
                        Text(versions.count, format: .number)
                        Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                            .accessibilityHidden(true)
                    }.frame(minHeight: Mono.minimumTarget)
                }
                .accessibilityValue(expanded ? Text("Развёрнуто") : Text("Свёрнуто"))
                .accessibilityIdentifier("pay.future")
                if expanded {
                    ForEach(versions) { version in
                        let stamp = PayEntryDisplay.instant(version.effective,
                            zone: TimeZone(identifier: version.zone) ?? .gmt, locale: region.locale, formats: region.choices)
                        PayFutureSummary(version: version)
                        Button("Изменить версию", systemImage: "pencil") { edit(version) }
                            .accessibilityHint(Text(verbatim: stamp))
                            .accessibilityIdentifier("pay.future.edit." + version.id.uuidString)
                        Button("Отменить версию", systemImage: "calendar.badge.minus", role: .destructive) {
                            withdraw(version)
                        }
                        .accessibilityHint(Text(verbatim: stamp))
                        .accessibilityIdentifier("pay.future.withdraw." + version.id.uuidString)
                    }
                }
            }
        }
    }
}

struct PayFutureContext {
    let page: PayPage
    let target: PayTimeline.Version
    let read: PayCorrectionRead
    let save: PayEditorSave

    func change(_ replacement: PayTimeline.Version?) -> PayFutureChange {
        PayFutureChange(target: target, replacement: replacement)
    }

    @MainActor func submit(_ change: PayFutureChange, check: PayFutureCheck) async -> LocalizedStringKey? {
        guard let source = check.source, let review = check.review, let consent = check.consent,
              change.target == target else {
            return PayFutureIssue.unconfirmed.message
        }
        do {
            let event = try await review.event(page: source, current: change, consent: consent, read: read)
            try Task.checkCancellation()
            guard change.start > .now else { return PayFutureIssue.elapsed.message }
            return await save(event, review.revision)
        } catch { return Self.message(error) }
    }

    static func message(_ error: any Error) -> LocalizedStringKey {
        if let conflict = error as? PayFutureReview.PremiumConflict {
            if conflict.issues.contains(where: \.negativeBasis) {
                return "В прогнозе удержания превысили начисления. Процент от отрицательного остатка не рассчитывается."
            }
            return "Измените условия или порядок совмещения доплат перед сохранением."
        }
        if let issue = error as? PayFutureIssue { return issue.message }
        if error is PayTrackingIssue {
            return "Уточните окончание перерыва в истории смен, чтобы рассчитать заработок."
        }
        return PayCorrectionCopy.message(error)
    }
}

struct PayFutureCheck {
    var request: UUID?
    var failure: LocalizedStringKey?
    var conflicts: [PayProjection.Conflict] = []
    var source: PayPage?
    var review: PayFutureReview?
    var consent: PayFutureConsent?

    func permits(_ change: PayFutureChange) -> Bool {
        guard request == nil, let review, source?.revision == review.revision, let consent,
              review.change == change, change.start > .now else {
            return false
        }
        return consent.authorizes(review)
    }
}

struct PayFutureWithdrawal: View {
    @Environment(\.profileLabels) private var profileLabels
    let context: PayFutureContext
    @State private var check = PayFutureCheck()

    var body: some View {
        let change = context.change(nil)
        MonoEditorSheet("Отменить версию", hasChanges: check.consent?.confirmed == true,
                        isValid: check.permits(change), save: submit) {
            Section {
                MonoRow(title: Text(verbatim: profileLabels[context.page.profile.id] ?? context.page.profile.name), symbol: "briefcase",
                        detail: Text(verbatim: context.target.zone))
                PayFutureSummary(version: context.target)
                MonoWarning("После сохранения эта версия не вступит в силу. Запись о ней останется в истории.")
            }
            PayFutureVerification(context: context, change: change, ready: true, check: $check)
        }
    }

    private func submit() async -> LocalizedStringKey? {
        let failure = await context.submit(context.change(nil), check: check)
        if failure != nil { check = PayFutureCheck() }
        return failure
    }
}

struct PayFutureVerification: View {
    let context: PayFutureContext
    let change: PayFutureChange
    let ready: Bool
    @Binding var check: PayFutureCheck

    var body: some View {
        Section("Проверка последствий") {
            if check.request != nil {
                ProgressView("Сверяем периоды и начисления")
                Button("Остановить проверку") { check = PayFutureCheck() }
            } else {
                Button("Сравнить прогнозы", systemImage: "arrow.left.arrow.right") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                    check = PayFutureCheck(request: UUID())
                }
                .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                .disabled(!ready)
                .accessibilityIdentifier("pay.future.review")
            }
            if let failure = check.failure, !check.conflicts.contains(where: \.negativeBasis) {
                MonoWarning(failure)
            }
            ForEach(Array(check.conflicts.enumerated()), id: \.offset) { _, conflict in
                PayOverlapNotice(conflict: conflict)
            }
        }
        .task(id: check.request) {
            guard let requestID = check.request else { return }
            do {
                let source = try await PayEditorRetry(original: context.page).forReview(read: context.read)
                let result = try await PayFutureReview.prepare(page: source, change: change, read: context.read)
                guard !Task.isCancelled, check.request == requestID else { return }
                check = PayFutureCheck(source: source, review: result, consent: PayFutureConsent(reviewID: result.id))
            } catch {
                guard !Task.isCancelled, check.request == requestID else { return }
                check = PayFutureCheck(failure: PayFutureContext.message(error),
                                       conflicts: (error as? PayFutureReview.PremiumConflict)?.issues ?? [])
            }
        }
        if let review = check.review, review.change == change, let consent = Binding($check.consent) {
            PayFutureDetails(review: review, consent: consent)
        }
    }
}

private extension PayFutureIssue {
    var message: LocalizedStringKey {
        switch self {
        case .elapsed:
            "Дата начала уже наступила. Обновите экран и при необходимости откройте исправление прошлых правил."
        case .order:
            "Укажите время строго после предыдущей версии и до следующей. Даты других версий не меняются."
        case .unchanged:
            "Измените условия оплаты или время начала перед проверкой."
        case .stale:
            "Данные или прогноз изменились. Повторите проверку. Если ошибка повторится, обновите экран заработка."
        case .unconfirmed:
            "Сравните прогнозы и подтвердите изменение запланированных правил."
        case .conflictingInputs:
            "После изменения одна единица будет оплачена дважды. Сверьте единицы выработки в связанных периодах."
        case .actualChanged:
            "Изменение затрагивает уже начисленные суммы. Сохранение остановлено."
        }
    }
}
