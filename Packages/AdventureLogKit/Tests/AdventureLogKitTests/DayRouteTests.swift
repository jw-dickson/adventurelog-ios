// AdventureLog for iOS — Copyright (C) 2026 the AdventureLog iOS contributors. GPL-3.0-or-later.

import Foundation
import Testing
@testable import AdventureLogKit

/// The Map tab's day: stops in time order and the line through them, on the synthetic trip.
@Suite("Day route")
struct DayRouteTests {
    let hobart = TimeZone(identifier: "Australia/Hobart")!
    let arrival = CalendarDate("2027-03-07")!
    let freycinet = CalendarDate("2027-03-08")!

    func plan(_ change: (inout CollectionDetail) -> Void = { _ in }) throws -> TripPlan {
        var trip = try Fixture.trip()
        change(&trip)
        return TripPlan(trip, fallbackTimeZone: hobart)
    }

    /// "Taxi.from" for a leg's start, the item's name for a place.
    func names(_ route: DayRoute) -> [String] {
        route.stops.map { stop in
            let name = stop.entry.item.title
            switch stop.role {
            case .place: return name
            case .departure: return name + ".from"
            case .arrival: return name + ".to"
            }
        }
    }

    /// On arrival day the itinerary lists the hotel, then the museum, then the kayak tour; the
    /// clock says kayak at 11, museum at 1, check-in at 2.
    @Test func stopsFollowTheClockNotTheItinerary() throws {
        let plan = try plan()
        let rows = try #require(plan.day(for: arrival)).entries.map(\.item.title)
        #expect(rows.firstIndex(of: "Harbourside Hotel")! < rows.firstIndex(of: "Harbour kayak tour")!)

        let route = DayRoute(arrival, in: plan)
        #expect(names(route) == [
            "Example Air EX 1501 SYD → HBA.from", "Example Air EX 1501 SYD → HBA.to",
            "Taxi: HBA airport → Harbourside Hotel.from", "Taxi: HBA airport → Harbourside Hotel.to",
            "Harbour kayak tour", "Tasmanian Museum and Art Gallery", "Harbourside Hotel",
        ])
        let times = route.stops.compactMap(\.time)
        #expect(times == times.sorted())
        #expect(route.stops.allSatisfy { $0.isOnRoute })
    }

    @Test func rowOrderDoesNotChangeTheRoute() throws {
        let reversed = try plan { trip in
            let max = trip.itinerary.map(\.order).max() ?? 0
            for index in trip.itinerary.indices { trip.itinerary[index].order = max - trip.itinerary[index].order }
        }
        #expect(names(DayRoute(arrival, in: reversed)) == names(DayRoute(arrival, in: try plan())))
        #expect(DayRoute(arrival, in: reversed).segments == DayRoute(arrival, in: try plan()).segments)
    }

    /// A place with no time stays right after the row before it: the museum, listed after the
    /// hotel, comes after check-in.
    @Test func anUntimedStopFollowsItsItineraryNeighbour() throws {
        let plan = try plan { trip in
            let index = trip.locations.firstIndex { $0.name == "Tasmanian Museum and Art Gallery" }!
            trip.locations[index].visits = []
        }
        let route = DayRoute(arrival, in: plan)
        #expect(names(route).suffix(3) == ["Harbour kayak tour", "Harbourside Hotel", "Tasmanian Museum and Art Gallery"])
        #expect(route.stops.last?.time == nil)
    }

    /// The flight is a straight line, the taxi and the drives between places follow roads, and
    /// stops at the same spot (the airport, the hotel the taxi pulls up at) aren't joined.
    @Test func segmentsJoinNeighboursTheWayTheyTravel() throws {
        let route = DayRoute(arrival, in: try plan())
        #expect(route.segments.map(\.travel) == [.direct, .driving, .driving, .driving, .driving])
        let stops = route.stops
        #expect(route.segments[0].from == stops[0].coordinate && route.segments[0].to == stops[1].coordinate)
        #expect(route.segments[1].from == stops[2].coordinate, "the taxi leaves from where the flight lands")
        #expect(route.segments[1].departure == stops[2].time)
        #expect(route.segments.last?.to == stops.last?.coordinate)
    }

    /// The car hire is picked up that morning and handed back two weeks later: its pick-up starts
    /// the day, its drop-off is a pin but not on the line.
    @Test func aHireDropOffIsOffTheLine() throws {
        let route = DayRoute(freycinet, in: try plan())
        #expect(names(route) == [
            "Car hire (Hobart → Hobart).from", "Drive Hobart → Freycinet.from", "Drive Hobart → Freycinet.to",
            "Bay Holiday Park", "Wineglass Bay Lookout", "Sunset cruise", "Car hire (Hobart → Hobart).to",
        ])
        #expect(route.stops.filter { !$0.isOnRoute }.map(\.id) == [route.stops.last!.id])
        #expect(route.segments.allSatisfy { $0.travel == .driving })
    }

    @Test func aDayWithNothingHasNoRoute() throws {
        let route = DayRoute(CalendarDate("2027-03-12")!, in: try plan())
        #expect(route.stops.isEmpty && route.segments.isEmpty)
    }
}

@Suite("Road paths")
struct RoadPathsTests {
    let carPark = ItemSummary.Coordinate(-42.120, 148.300)!
    let tourville = ItemSummary.Coordinate(-42.120, 148.340)!
    let now = ISO8601.parse("2027-03-07T20:00:00Z")!

    var drive: DayRoute.Segment { .init(from: carPark, to: tourville, travel: .driving) }

    @Test func aRecordedPathIsUsedUntilItsEndsMove() {
        var paths = RoadPaths()
        #expect(paths.needsLookup(drive, now: now))
        let road = [carPark, ItemSummary.Coordinate(-42.125, 148.320)!, tourville]
        paths.record(drive, path: road, at: now)
        #expect(!paths.needsLookup(drive, now: now.addingTimeInterval(30 * 24 * 3600)))
        #expect(paths.path(for: drive) == road)
        // A few metres off is the same path; the way back, or on foot, is not.
        let nudged = DayRoute.Segment(from: ItemSummary.Coordinate(-42.1202, 148.3001)!, to: tourville, travel: .driving)
        #expect(paths.path(for: nudged) == road)
        #expect(paths.path(for: .init(from: tourville, to: carPark, travel: .driving)) == nil)
        #expect(paths.path(for: .init(from: carPark, to: tourville, travel: .walking)) == nil)
    }

    @Test func noRouteIsAskedAgainAfterAWeekAndStraightLinesNever() {
        var paths = RoadPaths()
        paths.record(drive, path: nil, at: now)
        #expect(paths.path(for: drive) == nil)
        #expect(!paths.needsLookup(drive, now: now.addingTimeInterval(6 * 24 * 3600)))
        #expect(paths.needsLookup(drive, now: now.addingTimeInterval(7 * 24 * 3600)))
        #expect(!RoadPaths().needsLookup(.init(from: carPark, to: tourville, travel: .direct), now: now))
    }

    @Test func pathsAreThinnedAndOldOnesDropped() throws {
        // A road sampled every few metres: east along a straight, then a corner and north.
        let east = (0...100).map { ItemSummary.Coordinate(-42.120, 148.300 + Double($0) * 0.0002)! }
        let north = (1...100).map { ItemSummary.Coordinate(-42.120 + Double($0) * 0.0002, 148.320)! }
        let road = east + north
        var paths = RoadPaths()
        paths.record(drive, path: road, at: now)
        let kept = try #require(paths.path(for: drive))
        // Kept to about a metre.
        func near(_ a: ItemSummary.Coordinate, _ b: ItemSummary.Coordinate) -> Bool {
            abs(a.latitude - b.latitude) < 0.00001 && abs(a.longitude - b.longitude) < 0.00001
        }
        #expect(kept.count == 3, "the ends and the corner")
        #expect(zip(kept, [road[0], road[100], road[200]]).allSatisfy { near($0, $1) })

        let keptAll = !paths.prune(now: now.addingTimeInterval(RoadPaths.keepFor))
        let dropped = paths.prune(now: now.addingTimeInterval(RoadPaths.keepFor + 1))
        #expect(keptAll && dropped)
        #expect(paths.entries.isEmpty)
    }

    @Test func itSurvivesARoundTrip() throws {
        var paths = RoadPaths()
        paths.record(drive, path: [carPark, tourville], at: now)
        paths.record(.init(from: tourville, to: carPark, travel: .walking), path: nil, at: now)
        let data = try JSONEncoder().encode(paths)
        #expect(try JSONDecoder().decode(RoadPaths.self, from: data) == paths)
    }
}
