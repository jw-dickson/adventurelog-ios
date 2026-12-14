// AdventureLog for iOS — Copyright (C) 2026 the AdventureLog iOS contributors. GPL-3.0-or-later.

import Foundation
import Testing
@testable import AdventureLogKit

/// The Log by hand: marking planned rows and adding stops, with tracking off or alongside it.
@Suite("Manual log")
struct ManualLogTests {
    let d2 = CalendarDate("2027-03-08")!

    func plan() throws -> TripPlan {
        TripPlan(try Fixture.trip(), fallbackTimeZone: SyntheticDrive.hobart)
    }

    func row(_ title: String, in plan: TripPlan) throws -> TripPlan.Entry {
        try #require(plan.day(for: d2)?.entries.first { $0.item.title == title })
    }

    func local(_ date: Date?) -> String {
        guard let date else { return "–" }
        let clock = TripTime.clock(of: date, in: SyntheticDrive.hobart)
        return String(format: "%02d:%02d", clock.hour, clock.minute)
    }

    /// No route at all: the day is only what the person noted.
    @Test func withNoRouteTheMarksAreTheLog() throws {
        let plan = try plan()
        let hire = try row("Car hire (Hobart → Hobart)", in: plan)
        let lookout = try row("Wineglass Bay Lookout", in: plan)
        let cruise = try row("Sunset cruise", in: plan)
        var manual = ManualLog()
        manual.mark(hire.row.id, .done(at: nil))
        manual.mark(lookout.row.id, .done(at: SyntheticDrive.at("16:40")))
        manual.mark(cruise.row.id, .notDone)
        manual.save(.init(id: "a", title: "  Oyster farm  ", time: SyntheticDrive.at("12:30"), minutes: 25, note: "Buy a dozen"))

        let log = TripLog.day(d2, plan: plan, points: [], manual: manual, now: SyntheticDrive.at("21:00"))
        func find(_ id: String) throws -> LogRow { try #require(log.rows.first { $0.rowID == id }) }

        #expect(try find(hire.row.id).status == .done)
        #expect(try find(hire.row.id).detail == "Marked done")
        #expect(try find(hire.row.id).isManual)
        // A time given by hand is checked against the plan like a tracked one.
        let late = try find(lookout.row.id)
        #expect(late.status == .late(minutes: 40) && local(late.actualStart) == "16:40" && late.isManual)
        #expect(try find(cruise.row.id).status == .skipped)
        #expect(try find(cruise.row.id).detail == "Didn't happen")

        let added = try #require(log.rows.first { $0.manualStopID == "a" })
        #expect(added.title == "Oyster farm" && added.status == .unplanned)
        #expect(added.detail == "Added by you · 25 min" && added.note == "Buy a dozen")
        #expect(added.coordinate == nil)

        #expect(log.plannedDone == 2 && log.plannedCount == 5)
        // Unmarked rows still read from the clock.
        #expect(log.rows.filter { $0.rowID != nil && !$0.isManual }.allSatisfy { $0.status == .missed })
    }

    @Test func marksWinOverTrackingButAnUntimedOneKeepsTrackedTimes() throws {
        let plan = try plan()
        let park = try row("Bay Holiday Park", in: plan)
        let lookout = try row("Wineglass Bay Lookout", in: plan)
        var manual = ManualLog()
        manual.mark(park.row.id, .done(at: nil))
        manual.mark(lookout.row.id, .notDone)
        let log = TripLog.day(d2, plan: plan, points: SyntheticDrive.day, manual: manual, now: SyntheticDrive.at("21:00"))

        let parkRow = try #require(log.rows.first { $0.rowID == park.row.id })
        #expect(parkRow.detail == "Stayed 3 h 5 min" && !parkRow.isManual, "tracking agrees, so its times stay")
        #expect(log.rows.first { $0.rowID == lookout.row.id }?.detail == "Didn't happen")
        // The lookout's stop isn't claimed by the row marked not done, so it's an unplanned stop.
        #expect(log.rows.contains { $0.status == .unplanned && !$0.isManual && local($0.actualStart) == "16:20" })
        #expect(log.plannedDone == 4)
    }

    /// A time given by hand replaces the tracked one, and the stop tracking saw isn't listed again.
    @Test func aTimedMarkStillClaimsTheTrackedStop() throws {
        let plan = try plan()
        let lookout = try row("Wineglass Bay Lookout", in: plan)
        var manual = ManualLog()
        manual.mark(lookout.row.id, .done(at: SyntheticDrive.at("16:40")))
        let log = TripLog.day(d2, plan: plan, points: SyntheticDrive.day, manual: manual, now: SyntheticDrive.at("21:00"))
        let marked = try #require(log.rows.first { $0.rowID == lookout.row.id })
        #expect(local(marked.actualStart) == "16:40" && marked.isManual)
        #expect(!log.rows.contains { $0.status == .unplanned && local($0.actualStart) == "16:20" })
        #expect(log.rows.filter { $0.status == .unplanned }.count == 1, "only the stop at Swansea")

        // Also when a geofence saw the arrival.
        let events = [PlaceEvent(rowID: lookout.row.id, kind: .arrived, time: SyntheticDrive.at("16:21"))]
        let fenced = TripLog.day(d2, plan: plan, points: SyntheticDrive.day, events: events, manual: manual,
                                 now: SyntheticDrive.at("21:00"))
        #expect(local(fenced.rows.first { $0.rowID == lookout.row.id }?.actualStart) == "16:40")
        #expect(fenced.rows.filter { $0.status == .unplanned }.count == 1, "only the stop at Swansea")
        let unmarked = TripLog.day(d2, plan: plan, points: SyntheticDrive.day, events: events, now: SyntheticDrive.at("21:00"))
        #expect(unmarked.rows.filter { $0.status == .unplanned }.count == 1, "a geofenced visit claims its stop too")
    }

    /// A stop jotted down near one tracking found names it, rather than showing twice.
    @Test func anAddedStopNamesTheDetectedOne() throws {
        var manual = ManualLog()
        manual.save(.init(id: "s", title: "Swansea bakery", time: SyntheticDrive.at("12:30")))
        manual.save(.init(id: "later", title: "Fuel", time: SyntheticDrive.at("21:30"), minutes: 0))
        manual.save(.init(id: "blank", title: "   ", time: SyntheticDrive.at("12:00")))
        #expect(manual.stops.count == 2, "a stop with no name isn't kept")
        #expect(manual.stops.last?.minutes == nil)

        let log = TripLog.day(d2, plan: try plan(), points: SyntheticDrive.day, manual: manual, now: SyntheticDrive.at("22:00"))
        let rows = log.rows.map { "\(local($0.actualStart)) \($0.title) · \($0.detail)" }
        #expect(rows == [
            "08:55 Car hire (Hobart → Hobart) · Stayed 55 min",
            "10:58 Drive Hobart → Freycinet · Took 2 h 7 min",
            "12:30 Swansea bakery · Added by you · 12 min",
            "13:05 Bay Holiday Park · Stayed 3 h 5 min",
            "16:20 Wineglass Bay Lookout · 20 min later than planned",
            "17:00 Sunset cruise · Stayed 3 h 35 min",
            "21:30 Fuel · Added by you",
        ])
        let bakery = try #require(log.rows.first { $0.manualStopID == "s" })
        #expect(bakery.coordinate != nil, "it takes the detected stop's position, for the GPX")
    }

    @Test func editingAndRemovingStopsAndOtherDays() throws {
        var manual = ManualLog()
        manual.save(.init(id: "x", title: "Market", time: SyntheticDrive.at("09:00")))
        manual.save(.init(id: "x", title: "Salamanca market", time: SyntheticDrive.at("09:15"), note: " "))
        #expect(manual.stops.count == 1 && manual.stops[0].title == "Salamanca market" && manual.stops[0].note == nil)
        let nextDay = SyntheticDrive.at("09:00").addingTimeInterval(86_400)
        manual.save(.init(id: "y", title: "Bakery", time: nextDay))
        #expect(manual.stops(on: d2, in: SyntheticDrive.hobart).map(\.id) == ["x"])
        manual.removeStop(id: "x")
        manual.mark("r", .notDone)
        manual.mark("r", nil)
        #expect(manual.marks.isEmpty && manual.stops.map(\.id) == ["y"])

        // It survives a round trip, as it's saved on the phone.
        manual.mark("r", .done(at: SyntheticDrive.at("10:00")))
        manual.mark("q", .done(at: nil))
        let data = try JSONEncoder().encode(manual)
        #expect(try JSONDecoder().decode(ManualLog.self, from: data) == manual)
    }
}
