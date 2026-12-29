import Foundation
import Testing
@testable import Worktact

@Suite struct PayEditorTests {
    private let start = Date(timeIntervalSince1970: 72_000) // 20:00 UTC, synthetic.

    private func row(_ kind: PayDraftKind, _ amount: String, _ basis: PayDraftBasis? = nil,
                     unit: String = "") -> PayComponentDraft {
        var result = PayComponentDraft(kind)
        result.name = String(describing: kind)
        result.amount = amount
        result.basis = basis
        result.unit = unit
        return result
    }

    private func control() -> PayVersionDraft {
        var draft = PayVersionDraft(zone: "UTC", currencyCode: "RUB", source: nil,
                                    now: start.addingTimeInterval(-3600))
        let base = row(.hourly, "350,00")
        var extra = row(.premiumPercent, "20")
        extra.source = base.id
        extra.night = true
        draft.bases = [base]
        draft.additions = [extra]
        draft.nightStart = "22:00"
        draft.nightEnd = "06:00"
        draft.scale = 2
        draft.rounding = .nearestEven
        return draft
    }

    @Test func changingTheEffectiveInstantRequiresFreshConsentEvenWithinOneRepeatedHour() throws {
        let zone = "America/New_York"
        let calendar = WorkCalendar(timeZone: try #require(TimeZone(identifier: zone)))
        let day = try #require(LocalDay(year: 2024, month: 11, day: 3))
        let oneThirty = try #require(WallTime(hour: 1, minute: 30))
        let first = try calendar.resolve(oneThirty, on: day)
        let second = try #require(first.secondOccurrence)
        let now = first.date.addingTimeInterval(-7200)
        var draft = PayVersionDraft(zone: zone, currencyCode: "USD", source: nil, now: now)
        draft.bases = [row(.hourly, "10")]
        draft.rounding = .nearestEven
        draft.scale = 2
        draft.effective = first.date
        draft.confirmed = true
        let accepted = try draft.version(forSaveAt: now)
        draft.effective = first.date
        #expect(draft.confirmed)
        draft.effective = second
        #expect(!draft.confirmed)
        #expect(throws: PayDraftIssue.effective) { try draft.version(forSaveAt: now) }
        let preview = try draft.version()
        #expect(preview.effective == second && preview.rules == accepted.rules)
        #expect(!draft.confirmed)
        draft.effective = first.date
        #expect(!draft.confirmed)
        draft.confirmed = true
        #expect(try draft.version(forSaveAt: now) == accepted)
    }

    @Test func emptyDraftHasNoFinancialDefaults() throws {
        var draft = PayVersionDraft(zone: "UTC", currencyCode: nil, source: nil, now: start)
        #expect(draft.bases.isEmpty && draft.currency.isEmpty)
        #expect(draft.scale == nil && draft.rounding == nil && draft.overlap == nil)
        #expect(!draft.confirmed && draft.nightStart.isEmpty)
        #expect(throws: PayDraftIssue.system) { try draft.version() }
        draft.combined = true
        draft.bases = [row(.hourly, "10")]
        #expect(throws: PayDraftIssue.combined) { try draft.version() }
        draft.combined = false
        #expect(throws: PayDraftIssue.currency) { try draft.version() }
        draft.currency = "USD"
        #expect(throws: PayDraftIssue.rounding) { try draft.version() }
    }

    @Test func futureOnlyAndExplicitConsent() throws {
        var draft = control()
        let earlier = start.addingTimeInterval(-60)
        #expect(throws: PayDraftIssue.effective) { try draft.version(forSaveAt: earlier) }
        draft.confirmed = true
        let first = try draft.version(forSaveAt: earlier)
        #expect(throws: PayDraftIssue.effective) { try draft.version(forSaveAt: start) }
        var next = PayVersionDraft(zone: "GMT+02:00", currencyCode: "USD", source: first, now: earlier)
        #expect(next.currency == "RUB" && next.id != first.id)
        next.currency = "USD"
        next.confirmed = true
        #expect(throws: PayDraftIssue.currency) { try next.version(forSaveAt: earlier) }
        next.currencyConfirmed = true
        #expect(throws: PayDraftIssue.zoneChange) { try next.version(forSaveAt: earlier) }
        next.zoneConfirmed = true
        _ = try next.version(forSaveAt: earlier)
        next.effective = first.effective
        #expect(!next.confirmed)
        #expect(throws: PayDraftIssue.effective) { try next.version(forSaveAt: earlier) }
        next.confirmed = true
        #expect(next.effective > earlier && !next.isFuture(earlier))
        #expect(throws: PayDraftIssue.effective) { try next.version(forSaveAt: earlier) }
        #expect(first.rules.currency.code == "RUB")
    }

    @Test func clockAndCalculatorAreUsedTogether() async throws {
        let version = try control().version()
        var example = PayCheckSample(start: start)
        let request = PayCheckRequest(version: version, sample: example)
        let full = try await request.result()
        #expect(full.paidMilliseconds == 43_200_000)
        #expect(try full.estimate.base?.amount == PayNumber("4200"))
        #expect(try full.estimate.gross?.amount == PayNumber("4760"))
        let window = PayCheckWindow(start: start.addingTimeInterval(4 * 3600), end: start.addingTimeInterval(4.5 * 3600))
        example.breaks = [PayCheckBreak(window: window, paid: true)]
        #expect(try example.evaluate(version) == full)
        example.breaks[0].paid = false
        #expect(try example.evaluate(version).estimate.gross?.amount == PayNumber("4550"))
        example.customPeriod = true
        example.period = .init(start: start, end: start.addingTimeInterval(4 * 3600))
        #expect(try example.evaluate(version).estimate.gross?.amount == PayNumber("1540"))
        example.breaks.append(PayCheckBreak(window: window, paid: true))
        #expect(throws: PayClock.Issue.conflictingRest) { try example.evaluate(version) }
    }

    @Test func theComparisonOwnsOnlyItsExtraInputsAndCannotInvalidateTheCurrentSample() throws {
        var draft = control()
        draft.additions = []
        draft.combined = true
        draft.bases = [row(.piece, "50", unit: "Box"), row(.fixed, "350", .perUnit, unit: "Shift")]
        let old = try draft.version()
        draft.bases[0].unit = "Pack"
        let edited = try draft.version()
        let fields = PayCheckInputs(proposed: edited.rules, original: old.rules)
        #expect(fields.current == [.quantity("Pack"), .units("Shift")])
        #expect(fields.comparison == [.quantity("Box")])
        #expect(PayCheckInputs(proposed: edited.rules, original: nil).comparison.isEmpty)
        #expect(PayCheckInputs(proposed: edited.rules, original: edited.rules).comparison.isEmpty)
        var sample = PayCheckSample(start: start)
        func set(_ key: PayCheckField, _ value: String) {
            var input = PayCheckValue(window: sample.work)
            input.first = value
            sample.values[key] = input
        }
        set(.units("Shift"), "1")
        set(.quantity("Pack"), "2,5")
        let current = PayCheckRequest(version: edited, sample: sample)
        set(.quantity("Box"), "invalid")
        #expect(current == PayCheckRequest(version: edited, sample: sample))
        #expect(try sample.evaluate(edited).estimate.net?.amount == PayNumber("475"))
        #expect(throws: PayDraftIssue.number) { try sample.evaluate(old) }
        set(.quantity("Box"), "3")
        let prior = PayCheckRequest(version: old, sample: sample, isOriginal: true)
        #expect(try prior.sample.evaluate(old).estimate.net?.amount == PayNumber("500"))
        set(.quantity("Pack"), "7")
        #expect(prior == PayCheckRequest(version: old, sample: sample, isOriginal: true))
        set(.units("Shift"), "2")
        #expect(prior != PayCheckRequest(version: old, sample: sample, isOriginal: true))
        #expect(try sample.evaluate(edited).estimate.net?.amount == PayNumber("1050"))
    }

    @Test func originalSampleNamesTheFailedDeductionWithoutBlockingItsRepair() throws {
        var draft = control()
        let percent = row(.percent, "10", .remaining)
        draft.deductions = [row(.fixed, "5000", .full), percent]
        let sample = PayCheckSample(start: start)
        let version = try draft.version()
        let original = PayCheckRequest(version: version, sample: sample, isOriginal: true)
        let candidate = PayCheckRequest(version: version, sample: sample)
        #expect(original != candidate)
        do {
            _ = try sample.evaluate(version)
            Issue.record("Expected an invalid basis for the second deduction")
        } catch {
            #expect(original.failure(error).components == [percent.id])
            #expect(!original.failure(error).blocksSave)
            #expect(candidate.failure(error).components == [percent.id])
            #expect(candidate.failure(error).blocksSave)
        }
        draft.deductions[0].amount = "50"
        #expect(try sample.evaluate(draft.version()).estimate.net?.amount == PayNumber("4239"))
        #expect(!original.failure(PayError.overlappingPremiums([percent.id])).blocksSave)
        #expect(candidate.failure(PayError.precisionLimit).blocksSave)
    }

    @Test func allRecipesRoundTripWithoutRewritingTheSource() throws {
        var draft = control()
        draft.combined = true
        draft.bases += [
            row(.fixed, "8", .perUnit, unit: "unit"), row(.salary, "500", .full),
            row(.piece, "1.25", unit: "kg"), row(.salary, "2", .plannedTime),
            row(.salary, "3", .actualTime), row(.fixed, "4", .plannedUnits),
            row(.fixed, "5", .actualUnits), row(.fixed, "6", .custom, unit: "ratio")
        ]
        var premium = row(.premiumRate, "0.05")
        premium.overtime = true
        premium.special = true
        premium.codes = [PayDraftCode(text: "a,b"), PayDraftCode(text: "c")]
        draft.additions += [
            row(.percent, "3", .base), row(.percent, "4", .grossSoFar),
            row(.fixed, "5", .full), premium
        ]
        draft.deductions = [
            row(.percent, "2", .base), row(.percent, "3", .gross), row(.percent, "4", .remaining),
            row(.fixed, "5", .perUnit, unit: "unit")
        ]
        draft.nightStart = "21:59:59"
        draft.specialDays = [try #require(LocalDay(year: 1970, month: 1, day: 1))]
        draft.overlap = .priority
        draft.priority = [premium.id, draft.additions[0].id]
        let first = try draft.version()
        var copy = PayVersionDraft(zone: "UTC", currencyCode: nil, source: first, now: start)
        let second = try copy.version()
        #expect(second.rules == first.rules)
        #expect(second.night == first.night)
        #expect(second.specialDays == first.specialDays)
        #expect(second.labels == first.labels)
        copy.additions[0].enabled = false
        copy.deductions[0].enabled = false
        let changed = try copy.version()
        #expect(changed.rules.overlap == .highestFirst([premium.id]))
        #expect(changed.labels.count == first.labels.count - 2)
        #expect(first.rules.deductions.count == 4)
    }

    @Test func invalidRatesAndConditionsBlockTheVersion() throws {
        var draft = control()
        draft.bases[0].amount = "-1"
        #expect(throws: PayDraftIssue.number) { try draft.version() }
        draft.bases[0].amount = "350"
        draft.nightEnd = "22:00"
        #expect(throws: PayDraftIssue.night) { try draft.version() }
        draft.nightEnd = "06:00"
        draft.additions[0].source = UUID()
        #expect(throws: PayDraftIssue.source) { try draft.version() }
        draft.additions[0].source = draft.bases[0].id
        draft.additions[0].night = false
        #expect(throws: PayDraftIssue.condition) { try draft.version() }
        draft.additions[0].codes = [.init(text: "x"), .init(text: "x")]
        #expect(throws: PayDraftIssue.condition) { try draft.version() }
        draft.additions[0].everySegment = true
        draft.bases.append(row(.salary, "2"))
        draft.combined = true
        #expect(throws: PayDraftIssue.basis) { try draft.version() }
        draft.bases[1] = row(.piece, "2")
        #expect(throws: PayDraftIssue.unit) { try draft.version() }
    }

    @Test func priorityKeepsTheOriginalPremiumReferencesThroughSwapAndReopen() throws {
        var draft = control()
        var first = row(.premiumRate, "2")
        var second = row(.premiumRate, "10")
        first.name = "Bonus"
        second.name = "Bonus"
        first.everySegment = true
        second.everySegment = true
        draft.additions = [first, second]
        draft.overlap = .priority
        let sample = PayCheckSample(start: start)
        let original = try draft.version()
        let titles = draft.componentTitles
        #expect(titles[first.id] == "№ 2 · Bonus · 2 RUB")
        #expect(titles[second.id] == "№ 3 · Bonus · 10 RUB")
        #expect(try sample.evaluate(original).estimate.gross?.amount == PayNumber("4224"))
        draft.priority = [second.id, first.id]
        let updated = try draft.version()
        #expect(try sample.evaluate(updated).estimate.gross?.amount == PayNumber("4320"))
        #expect(updated.componentTitles == original.componentTitles && updated.componentTitles == titles)
        #expect(updated.labels == original.labels)
        #expect(updated.labels.map(\.text) == ["hourly", "Bonus", "Bonus"])
        var copy = PayVersionDraft(zone: "UTC", currencyCode: nil, source: updated, now: start)
        #expect(copy.orderedPremiums == [second.id, first.id])
        #expect(copy.componentTitles == titles)
        copy.overlap = .reject
        #expect(throws: PayError.overlappingPremiums([first.id, second.id])) { try sample.evaluate(copy.version()) }
        #expect(try copy.version().componentTitles == titles)
    }

    @Test func equalRatesAndLiteralNumbersCannotMaskAConditionOrAnHourlySource() throws {
        var draft = control()
        draft.combined = true
        draft.bases.append(row(.hourly, "350"))
        draft.bases[0].name = "Hours"
        draft.bases[1].name = "ＨＯＵＲＳ"
        draft.additions[0].name = "Bonus"
        var second = row(.premiumPercent, "20")
        second.name = "bonus"
        second.source = draft.bases[1].id
        second.everySegment = true
        var literal = row(.fixed, "0", .full)
        literal.name = "№ 3 · Bonus"
        var inactive = row(.premiumRate, "20")
        inactive.name = "Bonus"
        inactive.enabled = false
        draft.additions = [inactive, draft.additions[0], second, literal]
        draft.overlap = .stack
        let snapshot = try draft.version()
        let labels = snapshot.componentLabels
        #expect(labels.numbered)
        #expect(Set(labels.titles.values).count == 5)
        #expect(labels.names[literal.id] == "№ 5 · № 3 · Bonus")
        #expect(labels.hourlySources[draft.additions[1].id] == "№ 1 · Hours · 350 RUB")
        #expect(labels.hourlySources[second.id] == "№ 2 · ＨＯＵＲＳ · 350 RUB")
        #expect(labels.titles[inactive.id] == nil)
        let editor = draft.componentLabels
        #expect(Set(editor.titles.values).count == 6)
        for (id, title) in labels.titles { #expect(editor.titles[id] == title) }
        draft.bases.removeLast()
        draft.combined = false
        #expect(draft.componentLabels.hourlySources[second.id] == nil)
        #expect(throws: PayDraftIssue.source) { try draft.version() }
    }

    @Test func percentDetailUsesTheAppliedVersionEvenWhenInputsAreMissingOrTheDraftChanges() throws {
        var draft = control()
        draft.bases[0].name = "Rate"
        draft.deductions = [row(.percent, "10", .gross)]
        let version = try draft.version()
        let line = draft.additions[0].id
        let calculation = try PayCheckSample(start: start).evaluate(version).estimate
        func money(_ text: String) throws -> PayMoney {
            try PayMoney(amount: PayNumber(text), currency: version.rules.currency)
        }
        #expect(try calculation.lines[1].result == .calculated(money("560"), using: .milliseconds(28_800_000)))
        #expect(try calculation.lines[2].result == .calculated(money("476"), using: .subtotal(money("4760"))))
        let labels = version.componentLabels
        #expect(labels.rows[line]?.amount == "20")
        #expect(labels.rows[calculation.lines[2].id]?.amount == "10")
        draft.bases[0].amount = "400"
        #expect(draft.componentLabels.hourlySources[line] == "Rate · 400 RUB")
        let incomplete = try PayCalculator(snapshot: version).calculate(PayFacts())
        #expect(incomplete.lines[1].result == .incomplete(.segments))
        #expect(incomplete.appliedVersion?.componentLabels.hourlySources[line] == "Rate · 350 RUB")
        #expect(version.componentTitles[line] == "premiumPercent")
    }

    @Test func eligiblePortionsAndExplicitPriority() throws {
        var draft = control()
        var extra = row(.premiumRate, "100")
        extra.overtime = true
        extra.codes = [.init(text: "X")]
        draft.additions.append(extra)
        #expect(throws: PayDraftIssue.overlap) { try draft.version() }
        draft.overlap = .reject
        var sample = PayCheckSample(start: start)
        #expect(throws: PayDraftIssue.eligibility) { try sample.evaluate(draft.version()) }
        let portion = PayCheckWindow(start: start.addingTimeInterval(3 * 3600), end: start.addingTimeInterval(4 * 3600))
        sample.values[.eligibility(.overtime)] = .init(extent: .part, window: portion)
        sample.values[.eligibility(.custom("X"))] = .init(extent: .entire, window: sample.work)
        #expect(throws: PayError.overlappingPremiums(draft.additions.map(\.id))) { try sample.evaluate(draft.version()) }
        draft.overlap = .priority
        draft.priority = [extra.id, draft.additions[0].id]
        #expect(try sample.evaluate(draft.version()).estimate.gross?.amount == PayNumber("4790"))
        draft.overlap = .stack
        #expect(try sample.evaluate(draft.version()).estimate.gross?.amount == PayNumber("4860"))
    }

    @Test func unitsSharesAndOutputAreExplicit() throws {
        var draft = control()
        draft.combined = true
        draft.bases = [
            row(.fixed, "20", .perUnit, unit: "shift"), row(.salary, "100", .actualTime),
            row(.piece, "10", unit: "kg")
        ]
        draft.additions = [row(.fixed, "5", .perUnit, unit: "shift")]
        let version = try draft.version()
        #expect(PayCheckField.fields(version.rules).count == 3)
        var sample = PayCheckSample(start: start)
        #expect(try sample.evaluate(version).estimate.gross == nil)
        sample.values[.units("shift")] = .init(first: "2", window: sample.work)
        sample.values[.quantity("kg")] = .init(first: "2,5", window: sample.work)
        sample.values[.share(.actualMilliseconds)] = .init(first: "1.5", second: "6", window: sample.work)
        #expect(try sample.evaluate(version).estimate.gross?.amount == PayNumber("100"))
        sample.values[.units("shift")]?.first = "1.5"
        #expect(throws: PayDraftIssue.count) { try sample.evaluate(version) }
        sample.values[.units("shift")]?.first = "0"
        sample.values[.share(.actualMilliseconds)]?.first = "0.00000001"
        #expect(throws: PayDraftIssue.share) { try sample.evaluate(version) }
    }

    @Test func specialDaysUseLocalMidnightAndOnlyEligibleTime() throws {
        var draft = control()
        var extra = row(.premiumRate, "25")
        extra.special = true
        draft.specialDays = [try #require(LocalDay(year: 1970, month: 1, day: 1))]
        draft.additions = [extra]
        let version = try draft.version()
        var sample = PayCheckSample(start: start)
        #expect(try sample.evaluate(version).estimate.gross?.amount == PayNumber("4300"))
        sample.breaks = [
            PayCheckBreak(window: .init(start: start.addingTimeInterval(3 * 3600),
                                        end: start.addingTimeInterval(5 * 3600)), paid: false)
        ]
        #expect(try sample.evaluate(version).estimate.gross?.amount == PayNumber("3575"))
        draft.effective = start.addingTimeInterval(7 * 24 * 3600)
        #expect(try sample.evaluate(draft.version()) == sample.evaluate(version))
    }

    @Test func disabledNightRuleCannotBreakAnOrdinaryCalculationInAGap() throws {
        let morning = Date(timeIntervalSince1970: 1_710_046_800)
        var draft = PayVersionDraft(zone: "America/New_York", currencyCode: "USD", source: nil, now: morning)
        draft.bases = [row(.hourly, "100")]
        draft.additions = [row(.premiumRate, "20")]
        draft.additions[0].night = true
        draft.additions[0].enabled = false
        draft.rounding = .nearestEven
        draft.scale = 2
        draft.nightEnd = "06:00"
        let sample = PayCheckSample(start: morning)
        for boundary in ["02:30", "20:0"] {
            draft.nightStart = boundary
            let version = try draft.version()
            #expect(version.night == nil)
            #expect(try sample.evaluate(version).estimate.net?.amount == PayNumber("1200"))
        }
        draft.additions[0].enabled = true
        #expect(throws: PayDraftIssue.night) { try draft.version() }
    }

    @Test func disabledHoursNeedNoExternalDecisionAndFirstCurrencyChangeRequiresConsent() throws {
        var draft = control()
        draft.additions[0].overtime = true
        var sample = PayCheckSample(start: start)
        sample.breaks = [.init(window: sample.work, paid: false)]
        #expect(try sample.evaluate(draft.version()).estimate.net?.amount == .zero)
        sample.breaks[0].paid = true
        #expect(throws: PayDraftIssue.eligibility) { try sample.evaluate(draft.version()) }
        draft.confirmed = true
        draft.currency = "EUR"
        #expect(throws: PayDraftIssue.currency) { try draft.version(forSaveAt: start.addingTimeInterval(-1)) }
        draft.currencyConfirmed = true
        #expect(try draft.version(forSaveAt: start.addingTimeInterval(-1)).rules.currency.code == "EUR")
    }

    @Test func labelsAndUnitsRequireVisibleSingleLineNames() throws {
        for bad in ["\u{2800}", "\u{093E}", "a\0b", "a\nb", "a\u{2028}b", "a\tb"] {
            var draft = control()
            draft.bases[0].name = bad
            #expect(throws: PayDraftIssue.label) { try draft.version() }
            #expect(!PayComponentDraft.validCode(bad))
        }
        #expect(PayComponentDraft.validCode("a b"))
    }

    @Test func invalidExamplesLeaveTheRecipeUntouched() throws {
        let draft = control()
        let version = try draft.version()
        var sample = PayCheckSample(start: start)
        sample.work.end = sample.work.start
        #expect(throws: PayDraftIssue.interval) { try sample.evaluate(version) }
        sample.work.end = start.addingTimeInterval(32 * 24 * 3600)
        #expect(throws: PayDraftIssue.interval) { try sample.evaluate(version) }
        sample.work.end = start.addingTimeInterval(3600)
        sample.customPeriod = true
        sample.period.start = sample.work.end
        #expect(throws: PayDraftIssue.period) { try sample.evaluate(version) }
        sample.customPeriod = false
        sample.breaks = [.init(window: sample.work)]
        #expect(throws: PayDraftIssue.rest) { try sample.evaluate(version) }
        #expect(try draft.version() == version)
    }
}
