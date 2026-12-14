// AdventureLog for iOS — Copyright (C) 2026 the AdventureLog iOS contributors. GPL-3.0-or-later.

import Foundation

/// One line of "plan vs what happened" (Design/review-1, 07).
public struct LogRow: Sendable, Hashable, Identifiable {
    public enum Status: Sendable, Hashable {
        /// Visited, on time or early.
        case done
        /// Visited, this many minutes after the planned start.
        case late(minutes: Int)
        /// Skipped on Today, or noted as not done.
        case skipped
        /// Its time has passed and the phone never went there.
        case missed
        /// Still ahead.
        case upcoming
        /// A stop that wasn't in the plan, found by tracking or added by hand.
        case unplanned
    }

    public let id: String
    public let title: String
    public let symbol: String
    public let status: Status
    public let plannedStart: Date?
    public let actualStart: Date?
    public let actualEnd: Date?
    /// The zone the times are shown in.
    public let zone: TimeZone
    public let coordinate: ItemSummary.Coordinate?
    /// The itinerary row, for planned items.
    public let rowID: String?
    public let itemID: String?
    /// A journey rather than a place: its times are leaving and arriving.
    public let isLeg: Bool
    /// The person noted it by hand (``ManualLog``) rather than tracking seeing it.
    public var isManual = false
    /// The person's note, for a stop they added.
    public var note: String?
    /// The ``ManualLog/Stop`` this row shows, to edit it.
    public var manualStopID: String?

    /// "12 min late · 14 min ride", "Unplanned stop · 22 min", "Not visited".
    public var detail: String {
        let stay = actualStart.flatMap { start in actualEnd.map { Int(($0.timeIntervalSince(start) / 60).rounded()) } }
        switch status {
        case .done where isManual:
            return "Marked done"
        case .skipped where isManual:
            return "Didn't happen"
        case .unplanned where isManual:
            return "Added by you" + (stay.map { " · \(ItemSummary.durationText(minutes: max($0, 1)))" } ?? "")
        case .done:
            if isLeg { return stay.map { "Took \(ItemSummary.durationText(minutes: max($0, 1)))" } ?? "On the way" }
            return stay.map { $0 > 0 ? "Stayed \(ItemSummary.durationText(minutes: $0))" : "Visited" } ?? "Visited"
        case .late(let minutes):
            if isLeg {
                let late = "Left \(ItemSummary.durationText(minutes: minutes)) late"
                return stay.map { late + " · took \(ItemSummary.durationText(minutes: max($0, 1)))" } ?? late
            }
            return "\(ItemSummary.durationText(minutes: minutes)) later than planned"
        case .skipped: return "Skipped"
        case .missed: return "Not visited"
        case .upcoming: return "Still to come"
        case .unplanned: return "Unplanned stop" + (stay.map { " · \(ItemSummary.durationText(minutes: max($0, 1)))" } ?? "")
        }
    }
}

/// What happened on one day of a trip, from the track and geofence events and what the person
/// noted by hand.
public struct DayLog: Sendable {
    public let date: CalendarDate
    public let rows: [LogRow]
    public let points: [TrackPoint]
    public let stops: [DetectedStop]
    public let drivenKilometres: Double
    /// Planned places, stays and legs visited, out of all of them.
    public let plannedDone: Int
    public let plannedCount: Int
    /// Ground travel the plan expected that day.
    public let plannedKilometres: Double?
}

public enum TripLog {
    /// Metres from a planned place within which a stop counts as visiting it.
    static func matchRadius(_ kind: ItemKind) -> Double { kind == .lodging ? 250 : 150 }
    /// Arriving later than this counts as late.
    static let lateAfter: TimeInterval = 10 * 60
    /// Unplanned stops shorter than this are left out of the log (they're still in the GPX).
    static let unplannedMinimum: TimeInterval = 10 * 60
    /// A stop added by hand names a detected stop when its time is this close to it.
    static let manualStopSlack: TimeInterval = 15 * 60

    /// The log for `date`. Points, events and manual stops can cover the whole trip; only the
    /// day's are used, by the local date in the trip's zone.
    ///
    /// What the person noted by hand wins over tracking: a row marked not done is not done, and a
    /// row marked done at a time was done then (any stop tracking matched to it is still its
    /// visit). Marked done with no time, a visit tracking saw
    /// keeps its times. A stop added by hand takes the place of an unplanned stop tracking found
    /// around the same time, so it gets its position and a name.
    public static func day(_ date: CalendarDate, plan: TripPlan, points: [TrackPoint], events: [PlaceEvent] = [],
                           skipped: Set<String> = [], manual: ManualLog = ManualLog(), now: Date) -> DayLog {
        let zone = plan.timeZone
        let dayPoints = points.filter { CalendarDate($0.time, in: zone) == date }.sorted { $0.time < $1.time }
        let stops = StopDetector.stops(in: dayPoints)
        // Stops a place claimed, and stops a leg only started or ended at: the place you drive to
        // is still that place's visit, and neither kind counts as an unplanned stop.
        var used = Set<Int>()
        var legEnds = Set<Int>()
        var rows: [LogRow] = []
        var plannedKilometres = 0.0

        for entry in plan.day(for: date)?.entries ?? [] {
            let summary = entry.summary(in: plan)
            guard TodayPlan.isPlace(summary.kind) else { continue }
            if case .transportation(let leg) = entry.item, leg.type != .plane, let km = leg.distance { plannedKilometres += km }
            // A hire that starts and ends in one place is a stop, not a journey.
            let isLeg: Bool = {
                guard summary.kind == .transportation, let from = summary.coordinate, let to = summary.destination else { return false }
                return LeaveBy.kilometres(from: from, to: to) > 0.3
            }()

            func row(_ status: LogRow.Status, start: Date? = nil, end: Date? = nil) -> LogRow {
                LogRow(id: entry.row.id, title: summary.title, symbol: summary.symbol, status: status,
                       plannedStart: summary.isAllDay ? nil : summary.start, actualStart: start, actualEnd: end,
                       zone: summary.startZone, coordinate: summary.coordinate, rowID: entry.row.id, itemID: entry.item.id,
                       isLeg: isLeg)
            }
            func visited(_ start: Date, _ end: Date?) -> LogRow {
                if let planned = summary.start, !summary.isAllDay, start.timeIntervalSince(planned) > lateAfter {
                    return row(.late(minutes: Int((start.timeIntervalSince(planned) / 60).rounded())), start: start, end: end)
                }
                return row(.done, start: start, end: end)
            }

            func noted(_ row: LogRow) -> LogRow {
                var row = row
                row.isManual = true
                return row
            }
            func tracked() -> LogRow {
                // A geofence saw it: the most direct evidence.
                let mine = events.filter { $0.rowID == entry.row.id && CalendarDate($0.time, in: zone) == date }.sorted { $0.time < $1.time }
                if let arrived = mine.first(where: { $0.kind == .arrived }) {
                    // The stop tracking saw there is this visit too, not an unplanned one.
                    if let point = summary.coordinate,
                       let index = nearest(stops, to: point, radius: matchRadius(summary.kind), around: arrived.time, used: used, preferEnd: false) {
                        used.insert(index)
                    }
                    return visited(arrived.time, mine.last(where: { $0.kind == .left && $0.time > arrived.time })?.time)
                }
                // A leg between two places: left the start, reached the end.
                if case .transportation(let leg) = entry.item, let from = summary.coordinate, let to = summary.destination,
                   LeaveBy.kilometres(from: from, to: to) > 0.3 {
                    guard leg.type != .plane,
                          let departure = nearest(stops, to: from, radius: 200, around: summary.start, used: [], preferEnd: true)
                    else { return row(passed(summary, now: now) ? .missed : .upcoming) }
                    let arrival = stops.indices.first { index in
                        stops[index].start > stops[departure].end && distance(stops[index], to) <= 200
                    }
                    let start = stops[departure].end
                    let end = arrival.map { stops[$0].start }
                    legEnds.insert(departure)
                    if let arrival { legEnds.insert(arrival) }
                    return visited(start, end)
                }
                // A place or a stay (or a hire that starts and ends in one place).
                if let point = summary.coordinate,
                   let index = nearest(stops, to: point, radius: matchRadius(summary.kind), around: summary.start, used: used, preferEnd: false) {
                    used.insert(index)
                    return visited(stops[index].start, stops[index].end)
                }
                return row(passed(summary, now: now) ? .missed : .upcoming)
            }

            switch manual.marks[entry.row.id] {
            case .notDone:
                rows.append(noted(row(.skipped)))
            case .done(let time?):
                // The person's time wins, but the stop tracking matched is still this visit's,
                // so it doesn't show again as an unplanned stop.
                _ = tracked()
                rows.append(noted(visited(time, nil)))
            case .done(nil):
                // Tracking may know when: keep its times if it saw the visit.
                let seen = tracked()
                switch seen.status {
                case .done, .late: rows.append(seen)
                default: rows.append(noted(row(.done)))
                }
            case nil:
                rows.append(skipped.contains(entry.row.id) ? row(.skipped) : tracked())
            }
        }

        let planned = rows.count
        let done = rows.filter { if case .done = $0.status { return true }; if case .late = $0.status { return true }; return false }.count
        // Stops added by hand, each naming the free detected stop closest to it in time, if any.
        for added in manual.stops(on: date, in: zone) {
            let near = stops.indices.filter { index in
                !used.contains(index) && !legEnds.contains(index)
                    && added.time >= stops[index].start.addingTimeInterval(-manualStopSlack)
                    && added.time <= stops[index].end.addingTimeInterval(manualStopSlack)
            }
            let match = near.min { abs(stops[$0].start.timeIntervalSince(added.time)) < abs(stops[$1].start.timeIntervalSince(added.time)) }
            if let match { used.insert(match) }
            var row = LogRow(id: "manual-\(added.id)", title: added.title, symbol: "square.and.pencil", status: .unplanned,
                             plannedStart: nil, actualStart: added.time,
                             actualEnd: added.end ?? match.map { max(stops[$0].end, added.time) },
                             zone: zone, coordinate: match.flatMap { stops[$0].coordinate }, rowID: nil, itemID: nil, isLeg: false)
            row.isManual = true
            row.note = added.note
            row.manualStopID = added.id
            rows.append(row)
        }
        for (index, stop) in stops.enumerated() where !used.contains(index) && !legEnds.contains(index) && stop.duration >= unplannedMinimum {
            rows.append(LogRow(id: "stop-\(Int(stop.start.timeIntervalSince1970))", title: "Unplanned stop", symbol: "mappin",
                               status: .unplanned, plannedStart: nil, actualStart: stop.start, actualEnd: stop.end,
                               zone: zone, coordinate: stop.coordinate, rowID: nil, itemID: nil, isLeg: false))
        }
        rows.sort { ($0.actualStart ?? $0.plannedStart ?? .distantFuture) < ($1.actualStart ?? $1.plannedStart ?? .distantFuture) }

        return DayLog(date: date, rows: rows, points: dayPoints, stops: stops,
                      drivenKilometres: StopDetector.kilometres(along: dayPoints),
                      plannedDone: done, plannedCount: planned,
                      plannedKilometres: plannedKilometres >= 1 ? plannedKilometres : nil)
    }

    /// The unused stop within `radius` closest in time to `around` (any stop that day when untimed).
    static func nearest(_ stops: [DetectedStop], to point: ItemSummary.Coordinate, radius: Double, around time: Date?,
                        used: Set<Int>, preferEnd: Bool) -> Int? {
        let candidates = stops.indices.filter { !used.contains($0) && distance(stops[$0], point) <= radius }
        guard let time else { return candidates.first }
        return candidates.min { a, b in
            let ta = preferEnd ? stops[a].end : stops[a].start
            let tb = preferEnd ? stops[b].end : stops[b].start
            return abs(ta.timeIntervalSince(time)) < abs(tb.timeIntervalSince(time))
        }
    }

    static func distance(_ stop: DetectedStop, _ point: ItemSummary.Coordinate) -> Double {
        guard let here = stop.coordinate else { return .infinity }
        return LeaveBy.kilometres(from: here, to: point) * 1000
    }

    /// An hour after it should have started (or the end of its day, untimed), and still no visit.
    static func passed(_ summary: ItemSummary, now: Date) -> Bool {
        if let start = summary.start, !summary.isAllDay { return now > start.addingTimeInterval(3600) }
        guard let day = summary.day else { return false }
        return CalendarDate(now, in: summary.startZone) > day
    }
}

/// A planned stop to watch with a geofence.
public struct WatchedPlace: Sendable, Hashable {
    public let rowID: String
    public let coordinate: ItemSummary.Coordinate
    public let radius: Double
}

extension TripLog {
    /// The day's places and stays still to come, soonest first, for geofences. Journeys are left
    /// out (their start and end are other places), and so are skipped rows and visits whose time
    /// has passed. iOS allows 20 regions per app; the default leaves room to spare.
    public static func placesToWatch(on date: CalendarDate, plan: TripPlan, skipped: Set<String> = [], now: Date,
                                     limit: Int = 15) -> [WatchedPlace] {
        var found: [(start: Date, place: WatchedPlace)] = []
        for entry in plan.day(for: date)?.entries ?? [] where !skipped.contains(entry.row.id) {
            let summary = entry.summary(in: plan)
            guard TodayPlan.isPlace(summary.kind), let point = summary.coordinate else { continue }
            if summary.kind == .transportation, let to = summary.destination, LeaveBy.kilometres(from: point, to: to) > 0.3 { continue }
            if passed(summary, now: now) { continue }
            let start = summary.isAllDay ? .distantFuture : (summary.start ?? .distantFuture)
            found.append((start, WatchedPlace(rowID: entry.row.id, coordinate: point, radius: matchRadius(summary.kind))))
        }
        return found.sorted { ($0.start, $0.place.rowID) < ($1.start, $1.place.rowID) }.prefix(limit).map(\.place)
    }
}
