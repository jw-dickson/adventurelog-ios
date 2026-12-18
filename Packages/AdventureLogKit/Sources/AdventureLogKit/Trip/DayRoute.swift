// AdventureLog for iOS — Copyright (C) 2026 the AdventureLog iOS contributors. GPL-3.0-or-later.

import Foundation

/// One day's places in the order they happen, and the line through them on the Map tab.
///
/// The order comes from the times, not from the itinerary's row order: each place at its start,
/// each journey's start at its departure and its end at its arrival. Something with no time (or
/// all day) stays right after whatever comes before it in the itinerary, so it keeps its place
/// among its neighbours rather than falling to one end of the day. Equal times keep itinerary order.
public struct DayRoute: Sendable, Hashable {
    public struct Stop: Sendable, Hashable, Identifiable {
        public enum Role: String, Sendable, Hashable {
            /// A place, a stay, or anything else at one spot.
            case place
            /// Where a journey starts.
            case departure
            /// Where a journey ends.
            case arrival
        }

        public let entry: TripPlan.Entry
        public let summary: ItemSummary
        public let role: Role
        public let coordinate: ItemSummary.Coordinate
        /// A place's start, a journey's departure or arrival; `nil` when untimed or all day.
        public let time: Date?
        /// Part of the line through the day. A hire's drop-off isn't: it's back where it started,
        /// or days later.
        public let isOnRoute: Bool

        public var id: String {
            switch role {
            case .place: return entry.row.id
            case .departure: return entry.row.id + ".from"
            case .arrival: return entry.row.id + ".to"
            }
        }
    }

    /// One stretch of the line, between two stops next to each other in time.
    public struct Segment: Sendable, Hashable {
        public enum Travel: String, Codable, Sendable, Hashable {
            /// Along roads by car: the default between places.
            case driving
            /// Along footpaths, for a journey planned on foot.
            case walking
            /// A straight line: a flight, a train or a crossing by sea.
            case direct
        }

        public let from: ItemSummary.Coordinate
        public let to: ItemSummary.Coordinate
        public let travel: Travel
        /// When it's planned to set off, when known.
        public let departure: Date?

        public init(from: ItemSummary.Coordinate, to: ItemSummary.Coordinate, travel: Travel, departure: Date? = nil) {
            self.from = from
            self.to = to
            self.travel = travel
            self.departure = departure
        }

        public var key: RoadPaths.Key { RoadPaths.Key(from: from, to: to, travel: travel) }
    }

    public let date: CalendarDate
    /// Every stop with a location, soonest first.
    public let stops: [Stop]
    /// The line through the on-route stops, in order. Stops at the same spot are joined.
    public let segments: [Segment]

    /// A journey at least this long is a hire, not a drive: its end isn't on the day's line.
    static let hireLength: TimeInterval = 24 * 3600
    /// Stops closer than this are the same spot, with nothing to draw between them.
    static let samePlaceKilometres = 0.05

    public init(_ date: CalendarDate, in plan: TripPlan) {
        self.date = date
        var placed: [(stop: Stop, anchor: Date?, sequence: Int)] = []
        var anchor: Date?
        for entry in plan.day(for: date)?.entries ?? [] {
            let summary = entry.summary(in: plan)
            func add(_ role: Role, _ coordinate: ItemSummary.Coordinate?, time: Date?, onRoute: Bool = true) {
                if let time { anchor = time }
                guard let coordinate else { return }
                placed.append((Stop(entry: entry, summary: summary, role: role, coordinate: coordinate, time: time,
                                    isOnRoute: onRoute), time ?? anchor, placed.count))
            }
            let start = summary.isAllDay ? nil : summary.start
            if case .transportation = entry.item {
                let end = summary.isAllDay ? nil : summary.end
                let isHire: Bool = {
                    if let from = summary.coordinate, let to = summary.destination,
                       LeaveBy.kilometres(from: from, to: to) <= ReminderPlanner.sameplaceKilometres { return true }
                    if let start = summary.start, let end = summary.end, end.timeIntervalSince(start) >= Self.hireLength { return true }
                    return false
                }()
                add(.departure, summary.coordinate, time: start)
                // An arrival saved before its departure is taken to be at the departure.
                let arrival = end.map { end in start.map { max($0, end) } ?? end }
                add(.arrival, summary.destination, time: arrival, onRoute: !isHire)
            } else {
                add(.place, summary.coordinate, time: start)
            }
        }
        // Untimed stops carry the time of what came before them; nothing before them, the start of the day.
        let ordered = placed.sorted { a, b in
            let ta = a.anchor ?? .distantPast
            let tb = b.anchor ?? .distantPast
            return ta != tb ? ta < tb : a.sequence < b.sequence
        }.map(\.stop)
        self.stops = ordered
        self.segments = Self.segments(through: ordered)
    }

    private typealias Role = Stop.Role

    static func segments(through stops: [Stop]) -> [Segment] {
        let onRoute = stops.filter(\.isOnRoute)
        var segments: [Segment] = []
        for (a, b) in zip(onRoute, onRoute.dropFirst()) {
            guard LeaveBy.kilometres(from: a.coordinate, to: b.coordinate) > samePlaceKilometres else { continue }
            let travel: Segment.Travel
            // A journey's own two ends go the way it travels; between places it's a drive.
            if a.role == .departure, b.role == .arrival, a.entry.row.id == b.entry.row.id,
               case .transportation(let leg) = a.entry.item {
                switch leg.type {
                case .plane, .train, .boat: travel = .direct
                case .walking: travel = .walking
                default: travel = .driving
                }
            } else {
                travel = .driving
            }
            segments.append(Segment(from: a.coordinate, to: b.coordinate, travel: travel, departure: a.time))
        }
        return segments
    }
}
