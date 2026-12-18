// AdventureLog for iOS — Copyright (C) 2026 the AdventureLog iOS contributors. GPL-3.0-or-later.

import Foundation

/// The shape of the road between two stops, from Apple Maps, kept on the phone so the Map tab
/// draws the planned day along roads without asking again each time, and offline.
///
/// Keyed like `RouteTimes`: both ends rounded to about 100 m, so a stop moved a few metres keeps
/// its path and one moved further is asked again. Roads don't change with the time of day, so
/// there's one path per pair of ends. Paths are thinned to what shows on a map and kept a while
/// after they were looked up.
public struct RoadPaths: Codable, Sendable, Hashable {
    public struct Key: Codable, Sendable, Hashable, Comparable {
        public let ends: RouteTimes.Key
        public let travel: DayRoute.Segment.Travel

        public init(from a: ItemSummary.Coordinate, to b: ItemSummary.Coordinate, travel: DayRoute.Segment.Travel) {
            ends = RouteTimes.Key(from: a, to: b)
            self.travel = travel
        }

        public static func < (a: Key, b: Key) -> Bool {
            a.ends != b.ends ? a.ends < b.ends : a.travel.rawValue < b.travel.rawValue
        }
    }

    public struct Entry: Codable, Sendable, Hashable {
        public let key: Key
        /// Latitude and longitude in turn, in hundred-thousandths of a degree (about a metre);
        /// empty when Apple Maps found no route.
        let points: [Int]
        public let fetched: Date

        public init(key: Key, path: [ItemSummary.Coordinate]?, fetched: Date) {
            self.key = key
            self.points = (path ?? []).flatMap { [Self.scaled($0.latitude), Self.scaled($0.longitude)] }
            self.fetched = fetched
        }

        static func scaled(_ degrees: Double) -> Int { Int((degrees * 100_000).rounded()) }

        /// The road, or `nil` when there's none (an island, a gap in Apple's map).
        public var path: [ItemSummary.Coordinate]? {
            guard points.count >= 4 else { return nil }
            return stride(from: 0, to: points.count - 1, by: 2).compactMap {
                ItemSummary.Coordinate(Double(points[$0]) / 100_000, Double(points[$0 + 1]) / 100_000)
            }
        }
    }

    /// Kept in key order so the saved file is stable.
    public private(set) var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = entries.sorted { $0.key < $1.key }
    }

    /// Paths not looked up again for this long are dropped; a "no route" is asked again sooner.
    public static let keepFor: TimeInterval = 60 * 24 * 3600
    public static let retryNoRouteAfter: TimeInterval = 7 * 24 * 3600
    /// At most this many paths are kept, the most recently looked up.
    public static let limit = 300
    /// Points closer than this to the line through their neighbours are dropped.
    public static let toleranceMetres = 10.0

    public func entry(for segment: DayRoute.Segment) -> Entry? {
        let key = segment.key
        return entries.first { $0.key == key }
    }

    /// The road for `segment`, when it's been looked up and has one.
    public func path(for segment: DayRoute.Segment) -> [ItemSummary.Coordinate]? {
        entry(for: segment)?.path
    }

    /// Whether `segment` should be looked up: never asked, or Apple Maps had no route a while ago.
    /// Straight segments never are.
    public func needsLookup(_ segment: DayRoute.Segment, now: Date) -> Bool {
        guard segment.travel != .direct else { return false }
        guard let entry = entry(for: segment) else { return true }
        return entry.path == nil && now.timeIntervalSince(entry.fetched) >= Self.retryNoRouteAfter
    }

    /// Keeps Apple Maps' answer for `segment`, thinned; `path` is `nil` for no route.
    public mutating func record(_ segment: DayRoute.Segment, path: [ItemSummary.Coordinate]?, at now: Date) {
        let key = segment.key
        let thinned = path.flatMap { $0.count >= 2 ? Self.thinned($0, tolerance: Self.toleranceMetres) : nil }
        entries.removeAll { $0.key == key }
        entries.append(Entry(key: key, path: thinned, fetched: now))
        if entries.count > Self.limit {
            let newest = entries.sorted { $0.fetched > $1.fetched }.prefix(Self.limit)
            entries = Array(newest)
        }
        entries.sort { $0.key < $1.key }
    }

    /// Drops paths looked up more than `keepFor` ago.
    /// - Returns: Whether anything was dropped.
    @discardableResult
    public mutating func prune(now: Date) -> Bool {
        let count = entries.count
        entries.removeAll { now.timeIntervalSince($0.fetched) > Self.keepFor }
        return entries.count != count
    }

    /// Ramer–Douglas–Peucker: the fewest points that stay within `tolerance` metres of `path`.
    /// The first and last points are always kept.
    static func thinned(_ path: [ItemSummary.Coordinate], tolerance: Double) -> [ItemSummary.Coordinate] {
        guard path.count > 2 else { return path }
        var keep = [Bool](repeating: false, count: path.count)
        keep[0] = true
        keep[path.count - 1] = true
        var pending = [(0, path.count - 1)]
        while let (first, last) = pending.popLast() {
            guard last > first + 1 else { continue }
            var farthest = first
            var distance = 0.0
            for index in (first + 1)..<last {
                let d = offset(of: path[index], from: path[first], to: path[last])
                if d > distance { distance = d; farthest = index }
            }
            if distance > tolerance {
                keep[farthest] = true
                pending.append((first, farthest))
                pending.append((farthest, last))
            }
        }
        return path.indices.filter { keep[$0] }.map { path[$0] }
    }

    /// Metres from `point` to the segment `a`–`b`, on a local flat projection (fine for the short
    /// spans a road path has between its points).
    static func offset(of point: ItemSummary.Coordinate, from a: ItemSummary.Coordinate, to b: ItemSummary.Coordinate) -> Double {
        let metresPerDegree = 111_320.0
        let scale = cos(a.latitude * .pi / 180)
        func local(_ c: ItemSummary.Coordinate) -> (x: Double, y: Double) {
            ((c.longitude - a.longitude) * metresPerDegree * scale, (c.latitude - a.latitude) * metresPerDegree)
        }
        let p = local(point)
        let e = local(b)
        let length = e.x * e.x + e.y * e.y
        let t = length > 0 ? max(0, min(1, (p.x * e.x + p.y * e.y) / length)) : 0
        let dx = p.x - t * e.x
        let dy = p.y - t * e.y
        return (dx * dx + dy * dy).squareRoot()
    }

    // Saved as a plain list, so the file reads as entries.
    public init(from decoder: any Decoder) throws {
        self.init(entries: try decoder.singleValueContainer().decode([Entry].self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(entries)
    }
}
