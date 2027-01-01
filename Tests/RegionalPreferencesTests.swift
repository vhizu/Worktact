import Foundation
import Testing
@testable import Worktact

struct RegionalPreferencesTests {
    private let sample = Date(timeIntervalSince1970: 1_756_507_945)

    @Test func onlyClosedLocalChoicesRoundTripAndMalformedValuesFallBackTogether() {
        var values = Set<String>()
        for date in RegionalPreferences.DateOrder.allCases {
            for clock in RegionalPreferences.Clock.allCases {
                for units in RegionalPreferences.Units.allCases {
                    var prefs = RegionalPreferences()
                    prefs.order = date
                    prefs.clock = clock
                    prefs.units = units
                    let encoded = prefs.stored
                    #expect(RegionalPreferences(stored: encoded) == prefs)
                    values.insert(encoded)
                }
            }
        }
        #expect(values.count == 48)
        #expect(values.contains(""))
        for bad in ["v2.yearFirst.twelve.metric", "v1.yearFirst.twelve.unknown",
                    "v1.dayFirst.bad.metric", "v1.monthFirst.twentyFour.us.extra",
                    "v1..twentyFour.metric", "v1.yearFirst.twelve", String(repeating: "x", count: 256)] {
            #expect(RegionalPreferences(stored: bad) == RegionalPreferences())
        }
    }

    @Test func regionalDisplayDoesNotChangeCurrencyLanguageCalendarRegionOrWeekStart() throws {
        for identifier in ["ru_RU", "en_US", "en_GB", "en_CA", "ru_RU@fw=wed;hours=h12"] {
            let base = Locale(identifier: identifier)
            #expect(RegionalPreferences().displayLocale(base) == base)
            for clock in RegionalPreferences.Clock.allCases {
                for units in RegionalPreferences.Units.allCases {
                    var prefs = RegionalPreferences()
                    prefs.clock = clock
                    prefs.units = units
                    let display = prefs.displayLocale(base)
                    #expect(display.language == base.language)
                    #expect(display.region == base.region)
                    #expect(display.firstDayOfWeek == base.firstDayOfWeek)
                    #expect(display.currency == base.currency)
                    #expect(display.calendar.identifier == base.calendar.identifier)
                    #expect(display.timeZone == base.timeZone)
                    switch clock {
                    case .system: #expect(display.hourCycle == base.hourCycle)
                    case .twelve: #expect(display.hourCycle == .oneToTwelve)
                    case .twentyFour: #expect(display.hourCycle == .zeroToTwentyThree)
                    }
                    switch units {
                    case .system: #expect(display.measurementSystem == base.measurementSystem)
                    case .metric: #expect(display.measurementSystem == .metric)
                    case .british: #expect(display.measurementSystem == .uk)
                    case .american: #expect(display.measurementSystem == .us)
                    }
                    let money = try PayMoney(amount: PayNumber("2.5"), currency: PayCurrency("EUR"))
                    #expect(PayEntryDisplay.amount(money, locale: base) == PayEntryDisplay.amount(money, locale: display))
                }
            }
        }
    }

    @Test func dateOrderIsIndependentOfLanguageAndIncludesLocalDayOfEachInstant() throws {
        let day = try #require(LocalDay(year: 2025, month: 8, day: 29))
        let zone = try #require(TimeZone(secondsFromGMT: 10_800))
        for language in ["ru_RU", "en_US", "en_GB"] {
            let locale = Locale(identifier: language)
            let rows: [(RegionalPreferences.DateOrder, String, String)] = [
                (.dayFirst, "29.08.2025", "30.08.2025"), (.monthFirst, "08/29/2025", "08/30/2025"),
                (.yearFirst, "2025-08-29", "2025-08-30")
            ]
            for (order, utc, local) in rows {
                var preferences = RegionalPreferences()
                preferences.order = order
                preferences.clock = .twentyFour
                let full = RegionalDisplay(preferences, system: locale)
                #expect(full.date(sample, zone: .gmt) == utc)
                #expect(full.date(sample, zone: zone) == local)
                #expect(full.date(sample, zone: .gmt, time: .shortened).contains("22:52"))
                #expect(try PayEntryDisplay.day(day, locale: locale, formats: preferences) == utc)
                let stamped = PayEntryDisplay.instant(sample, zone: zone, locale: locale, formats: preferences)
                #expect(stamped.hasPrefix(local))
                #expect(stamped.contains("01:52:25"))
                #expect(stamped.contains("+03"))
                let answer = FormValue.date(year: 2025, month: 8, day: 29)
                #expect(WorkspaceFormPreview.clock(answer, locale: locale, formats: preferences) == utc)
                preferences.clock = .twelve
                let twelve = RegionalDisplay(preferences, system: locale)
                #expect(twelve.date(sample, zone: .gmt, time: .shortened).contains("10:52"))
                #expect(twelve.date(sample, zone: zone) == local)
            }
        }
    }

    @Test func customTimestampsRetainDSTDisambiguationAndSubsecondPrecision() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let day = try #require(LocalDay(year: 2024, month: 11, day: 3))
        let wall = try #require(WallTime(hour: 1, minute: 30))
        let resolved = try WorkCalendar(timeZone: zone).resolve(wall, on: day)
        let first = resolved.date
        let last = try #require(resolved.secondOccurrence)
        for order in RegionalPreferences.DateOrder.allCases {
            var prefs = RegionalPreferences()
            prefs.order = order
            prefs.clock = .twelve
            let display = RegionalDisplay(prefs, system: Locale(identifier: "en_US"))
            let start = display.stamp(first, zone: zone.identifier, exact: true)
            let end = display.stamp(last, zone: zone.identifier, exact: true)
            #expect(start != end)
            #expect(start.contains("-04"))
            #expect(end.contains("-05"))
            let span = try #require(WorkInterval(start: first, end: last.addingTimeInterval(0.125)))
            let interval = display.interval(span, zone: zone.identifier, exact: true, fractions: true)
            #expect(interval.contains(start))
            #expect(interval.contains("125"))
        }
    }
}
