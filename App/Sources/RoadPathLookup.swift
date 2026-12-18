// AdventureLog for iOS — Copyright (C) 2026 the AdventureLog iOS contributors. GPL-3.0-or-later.

import AdventureLogKit
import Foundation
import MapKit

/// Asks for the road between two stops, for drawing. Apple Maps on the phone; a stand-in in tests.
protocol RoadPathLookup: Sendable {
    /// The road's points, start to end, or `nil` when there's no route that way.
    /// - Throws: `RouteLookupError`.
    func path(for segment: DayRoute.Segment) async throws -> [ItemSummary.Coordinate]?
}

/// `MKDirections.calculate`: the first route Apple Maps suggests, as a line. Nothing else of it is used.
struct MapKitRoadPathLookup: RoadPathLookup {
    func path(for segment: DayRoute.Segment) async throws -> [ItemSummary.Coordinate]? {
        let request = MKDirections.Request()
        request.source = Self.item(segment.from)
        request.destination = Self.item(segment.to)
        request.transportType = segment.travel == .walking ? .walking : .automobile
        request.requestsAlternateRoutes = false
        let directions = MKDirections(request: request)
        // The completion-handler form, so only Sendable values cross back.
        let outcome: Outcome = await withCheckedContinuation { continuation in
            directions.calculate { response, error in
                if let polyline = response?.routes.first?.polyline {
                    var points = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: polyline.pointCount)
                    polyline.getCoordinates(&points, range: NSRange(location: 0, length: polyline.pointCount))
                    continuation.resume(returning: .path(points.compactMap { ItemSummary.Coordinate($0.latitude, $0.longitude) }))
                } else if let error = error as? MKError {
                    switch error.code {
                    case .directionsNotFound: continuation.resume(returning: .noRoute)
                    case .loadingThrottled: continuation.resume(returning: .throttled)
                    default: continuation.resume(returning: .unavailable)
                    }
                } else {
                    continuation.resume(returning: response == nil ? .unavailable : .noRoute)
                }
            }
        }
        switch outcome {
        case .path(let points): return points.count >= 2 ? points : nil
        case .noRoute: return nil
        case .throttled: throw RouteLookupError.throttled
        case .unavailable: throw RouteLookupError.unavailable
        }
    }

    private enum Outcome: Sendable {
        case path([ItemSummary.Coordinate])
        case noRoute
        case throttled
        case unavailable
    }

    private static func item(_ point: ItemSummary.Coordinate) -> MKMapItem {
        MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)))
    }
}

extension AppModel {
    /// Looks up the roads for the day on the Map tab that aren't known yet, in order, and keeps
    /// them for next time and offline. Shares drive times' pause when Apple Maps says to slow
    /// down, and their pace. Skipped for the offline UI-test seed.
    ///
    /// Runs in the map's task for the day shown: choosing another day cancels it after the
    /// lookup under way, so runs barely overlap.
    func updateRoadPaths(for route: DayRoute) async {
        guard credentials != nil, deviceStateLoaded, !LaunchOptions.current.offlineSeed else { return }
        let started = now
        if let paused = routeLookupsPausedUntil, started < paused { return }
        var seen: Set<RoadPaths.Key> = []
        let segments = route.segments
            .filter { roadPaths.needsLookup($0, now: started) && seen.insert($0.key).inserted }
            .prefix(Self.routeLookupsPerRun)
        let runSession = session
        let pruned = roadPaths.prune(now: started)
        guard !segments.isEmpty else {
            if pruned { saveDeviceState() }
            return
        }

        let lookup = roadPathLookup
        var changed = pruned
        var failuresInARow = 0
        lookups: for (index, segment) in segments.enumerated() {
            if index > 0 { try? await Task.sleep(for: Self.routeLookupGap) }
            guard session == runSession, !Task.isCancelled else { break lookups }
            do {
                let path = try await lookup.path(for: segment)
                guard session == runSession else { return }
                roadPaths.record(segment, path: path, at: now)
                changed = true
                failuresInARow = 0
            } catch RouteLookupError.throttled {
                guard session == runSession else { return }
                routeLookupsPausedUntil = now.addingTimeInterval(Self.routeLookupBackoff)
                break lookups
            } catch {
                guard session == runSession else { return }
                // Most likely offline: the straight line stands until the next visit to the map.
                failuresInARow += 1
                if failuresInARow >= Self.routeFailuresBeforeStopping { break lookups }
            }
        }
        if changed, session == runSession { saveDeviceState() }
    }
}
