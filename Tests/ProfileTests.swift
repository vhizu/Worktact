import Foundation
import Testing
@testable import Worktact

struct ProfileTests {
    @Test func profileCaptionsStayDistinctThroughArchiveAndDoNotRenameStoredProfiles() throws {
        var state = FoundationState()
        let first = WorkProfile(name: "Sample", zone: "UTC")
        let other = WorkProfile(name: "ＳＡＭＰＬＥ", zone: "UTC")
        let literal = WorkProfile(name: "Profile 1 · Sample", zone: "UTC")
        try state.apply(.save(first))
        #expect(state.profileCaptions(prefix: "Profile")[first.id] == first.name)
        try state.apply(.save(other))
        try state.apply(.save(literal))
        let names = state.profileCaptions(prefix: "Profile")
        #expect(names[first.id] == "Profile 1 · Sample")
        #expect(names[other.id] == "Profile 2 · " + other.name)
        #expect(names[literal.id] == "Profile 3 · " + literal.name)
        try state.apply(.archive(first.id, true), at: Date(timeIntervalSinceReferenceDate: 1))
        #expect(state.profileCaptions(prefix: "Profile") == names)
        #expect(state.profiles.map { $0.name } == [first.name, other.name, literal.name])
    }

    @Test func resettingCardOrderNeverRevealsPrivateEarningsOrChangesOtherVisibility() throws {
        var settings = Preferences()
        settings.modules = Set(Module.allCases)
        settings.cards.reverse()
        settings.hideTodayEarnings = true
        let index = try #require(settings.cards.firstIndex(where: { $0.id == .entries }))
        settings.cards[index].visible = false
        let hidden = Set(settings.cards.filter { !$0.visible }.map(\.id))
        #expect(hidden == [.income, .entries, .mascot])
        settings.modules.remove(.earnings)
        settings.resetCardOrder()
        settings.modules.insert(.earnings)
        #expect(settings.cards.map(\.id) == TodayCard.allCases)
        #expect(Set(settings.cards.filter { !$0.visible }.map(\.id)) == hidden)
        #expect(settings.hideTodayEarnings)
        settings.hideTodayEarnings = false
        #expect(settings.availableCards.contains { $0.id == .income && $0.visible })
        #expect(!settings.hideTodayEarnings)
        #expect(Set(settings.cards.filter { !$0.visible }.map(\.id)) == [.entries, .mascot])
    }

    @Test func appReleaseAllowsOnlyShortNumericComponents() {
        for number in ["0", "1.0", "1.0.12", "012345678901", "123.4567.890"] {
            let release = AppRelease(version: number, build: number)
            #expect(release.version == number)
            #expect(release.build == number)
        }
    }

    @Test func invalidReleaseNumbersStayOutOfDiagnosticsAndFeedback() {
        let samples: [String?] = [nil, "", ".", "1.", ".1", "1..2", "1.2.3.4", "1234567890123",
                                  "1.0\n", "1.0\u{0}7", "2/3", "１", "٢", "1\u{202E}2", " 2", "-4"]
        for sample in samples {
            let release = AppRelease(version: sample, build: "42")
            #expect(release.version == nil)
            #expect(release.build == "42")
            let other = AppRelease(version: "1.0", build: sample)
            #expect(other.build == nil)
            let report = Diagnostics(release: other, backupIssue: false)
            #expect(report.version == "1.0")
            #expect(report.build == "unknown")
        }
    }

    @Test func diagnosticsNeverEchoUntrustedStrings() {
        let report = Diagnostics(version: "Example Work", build: "A/B", backupIssue: true)
        #expect(report.report == "Worktact\nversion=unknown\nbuild=unknown\nschema=8\nbackupWarning=true")
        let valid = Diagnostics(version: "1.0", build: "42", backupIssue: false)
        #expect(valid.report == "Worktact\nversion=1.0\nbuild=42\nschema=8\nbackupWarning=false")
    }

    @Test func preferredProfileIsIndependentOfSelection() throws {
        var model = FoundationState()
        let a = WorkProfile(name: "  Alpha  ")
        let b = WorkProfile(name: "Beta")
        try model.apply(.save(a))
        try model.apply(.save(b))
        #expect(model.selected == b.id)
        #expect(model.preferred == a.id)
        try model.apply(.prefer(b.id))
        try model.apply(.select(a.id))
        #expect(model.current?.name == "Alpha")
        #expect(model.preferred == b.id)
        try model.apply(.archive(a.id, true), at: Date(timeIntervalSinceReferenceDate: 1))
        #expect(model.current?.id == b.id)
        try model.apply(.archive(b.id, true), at: Date(timeIntervalSinceReferenceDate: 2))
        #expect(model.selected == nil)
        #expect(model.preferred == nil)
        #expect(model.profiles.count == 2)
        try model.apply(.archive(a.id, false), at: Date(timeIntervalSinceReferenceDate: 3))
        #expect(model.selected == a.id)
        #expect(model.preferred == a.id)
    }

    @Test func draftAndStaleVersions() throws {
        var model = FoundationState()
        try model.apply(.save(WorkProfile(name: "A")))
        var draft = try #require(model.current)
        draft.name = "B"
        #expect(model.current?.name == "A")
        try model.apply(.save(draft))
        #expect(model.current?.name == "B")
        #expect(throws: StoreFailure.stale) { try model.apply(.save(draft)) }
        #expect(model.current?.revision == 2)
    }

    @Test func malformedArchiveLinksAreRejected() throws {
        var model = FoundationState()
        try model.apply(.save(WorkProfile(name: "Sample")))
        let profile = try #require(model.current)
        var invalid = model
        invalid.profiles.append(profile)
        #expect(throws: StoreFailure.invalid) { try invalid.validate() }
        invalid = model
        invalid.preferred = UUID()
        #expect(throws: StoreFailure.invalid) { try invalid.validate() }
        invalid = model
        invalid.selected = nil
        #expect(throws: StoreFailure.invalid) { try invalid.validate() }
        invalid = model
        invalid.preferences.cards.append(CardPlacement(id: .income, visible: false))
        #expect(throws: StoreFailure.invalid) { try invalid.validate() }
        invalid = model
        invalid.profiles[0].zone = "Invalid/Zone"
        #expect(throws: StoreFailure.invalid) { try invalid.validate() }
    }

    @Test func hidingCardDoesNotDisableModule() throws {
        var model = FoundationState()
        var settings = Preferences()
        settings.modules = Set(Module.allCases)
        let income = try #require(settings.cards.firstIndex(where: { $0.id == .income }))
        settings.cards[income].visible = false
        try model.apply(.configure(settings), at: Date(timeIntervalSinceReferenceDate: 0))
        #expect(model.preferences.modules.contains(.earnings))
        settings.modules.remove(.earnings)
        try model.apply(.configure(settings))
        #expect(!model.preferences.availableCards.contains(where: { $0.id == .income }))
        settings.modules.insert(.earnings)
        try model.apply(.configure(settings))
        let restored = try #require(model.preferences.availableCards.first(where: { $0.id == .income }))
        #expect(!restored.visible)
    }

    @Test func invalidInputNeverMutatesTheWorkingCopy() throws {
        var model = FoundationState()
        try model.apply(.save(WorkProfile(name: "Example")))
        let before = model
        for name in ["   ", "Test\u{0}suffix"] {
            #expect(throws: StoreFailure.invalid) { try model.apply(.save(WorkProfile(name: name))) }
            #expect(model == before)
        }
        var preferences = model.preferences
        preferences.cards.removeLast()
        #expect(throws: StoreFailure.invalid) { try model.apply(.configure(preferences)) }
        #expect(model == before)
        model.revision = Int.max
        #expect(throws: StoreFailure.invalid) { try model.apply(.configure(Preferences())) }
        #expect(model.revision == Int.max)
    }
}
