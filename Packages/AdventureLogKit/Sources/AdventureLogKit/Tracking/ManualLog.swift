// AdventureLog for iOS — Copyright (C) 2026 the AdventureLog iOS contributors. GPL-3.0-or-later.

import Foundation

/// What the person noted on the Log by hand: whether planned items happened, and stops or
/// activities that weren't in the plan. It needs no location, so it works with tracking off, and
/// it fills in what tracking can't see. Kept on this phone only, like the route.
public struct ManualLog: Codable, Sendable, Hashable {
    public enum Mark: Codable, Sendable, Hashable {
        /// It happened, at this time when the person gave one.
        case done(at: Date?)
        /// It didn't happen.
        case notDone
    }

    /// Something done that wasn't in the plan.
    public struct Stop: Codable, Sendable, Hashable, Identifiable {
        public var id: String
        public var title: String
        /// When it started.
        public var time: Date
        /// How long it took, when the person said.
        public var minutes: Int?
        public var note: String?

        public init(id: String = UUID().uuidString, title: String, time: Date, minutes: Int? = nil, note: String? = nil) {
            self.id = id
            self.title = title
            self.time = time
            self.minutes = minutes
            self.note = note
        }

        public var end: Date? { minutes.map { time.addingTimeInterval(TimeInterval($0 * 60)) } }
    }

    /// Marks by itinerary row id.
    public var marks: [String: Mark]
    public var stops: [Stop]

    public init(marks: [String: Mark] = [:], stops: [Stop] = []) {
        self.marks = marks
        self.stops = stops
    }

    public var isEmpty: Bool { marks.isEmpty && stops.isEmpty }

    /// Sets a row's mark; `nil` clears it, so the row goes back to what tracking saw.
    public mutating func mark(_ rowID: String, _ mark: Mark?) {
        marks[rowID] = mark
    }

    /// Adds a stop, or replaces the one with the same id.
    public mutating func save(_ stop: Stop) {
        var stop = stop
        stop.title = stop.title.trimmingCharacters(in: .whitespacesAndNewlines)
        stop.note = stop.note.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        if let minutes = stop.minutes, minutes <= 0 { stop.minutes = nil }
        guard !stop.title.isEmpty else { return }
        if let index = stops.firstIndex(where: { $0.id == stop.id }) {
            stops[index] = stop
        } else {
            stops.append(stop)
        }
    }

    public mutating func removeStop(id: String) {
        stops.removeAll { $0.id == id }
    }

    /// The stops on `date`, by the local date in `zone`, earliest first.
    public func stops(on date: CalendarDate, in zone: TimeZone) -> [Stop] {
        stops.filter { CalendarDate($0.time, in: zone) == date }.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
    }
}
