// AdventureLog for iOS — Copyright (C) 2026 the AdventureLog iOS contributors. GPL-3.0-or-later.

import AdventureLogKit
import Foundation
import Testing
@testable import ALStore

@Suite("Device state")
struct DeviceStateStoreTests {
    func makeStore() -> (DeviceStateStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "al-device-\(UUID().uuidString)")
        return (DeviceStateStore(directory: directory), directory)
    }

    @Test func unsentEditsAndSkipsSurviveARelaunch() async throws {
        let (store, directory) = makeStore()
        var state = await store.load()
        #expect(state == DeviceStateStore.State())
        state.outbox.enqueue(.editNote(.init(noteID: "n", noteName: "Tips", baseContent: "", content: "Ferry at 9")), tripID: "t", at: .now)
        state.skipped["t"] = ["row-1"]
        let leg = RouteTimes.Leg(from: ItemSummary.Coordinate(-42.12, 148.30)!, to: ItemSummary.Coordinate(-42.12, 148.34)!,
                                 departure: .now)
        state.routes.record(leg, seconds: 600, at: .now)
        state.manual["t"] = ManualLog(marks: ["row-2": .done(at: Date(timeIntervalSince1970: 1_804_500_000)), "row-3": .notDone],
                                      stops: [.init(id: "s", title: "Bakery", time: Date(timeIntervalSince1970: 1_804_501_000), minutes: 20)])
        try await store.save(state)

        let relaunched = DeviceStateStore(directory: directory)
        let loaded = await relaunched.load()
        #expect(loaded == state)
        #expect(loaded.outbox.waitingCount == 1)
        #expect(loaded.manual["t"]?.stops.first?.title == "Bakery")
    }

    @Test func stateSavedBeforeTheManualLogStillLoads() async throws {
        let (store, directory) = makeStore()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"skipped":{"t":["r"]}}"#.utf8).write(to: directory.appending(path: "device-state.json"))
        let loaded = await store.load()
        #expect(loaded.skipped == ["t": ["r"]] && loaded.manual.isEmpty)
    }

    @Test func unreadableStateStartsEmptyAndRemoveAllDeletes() async throws {
        let (store, directory) = makeStore()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appending(path: "device-state.json"))
        #expect(await store.load() == DeviceStateStore.State())
        try await store.save(DeviceStateStore.State(skipped: ["t": ["r"]]))
        try await store.removeAll()
        #expect(await store.load() == DeviceStateStore.State())
        try await store.removeAll() // nothing there: still fine
    }
}
