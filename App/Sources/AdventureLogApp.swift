// AdventureLog for iOS — Copyright (C) 2026 the AdventureLog iOS contributors. GPL-3.0-or-later.

import ALDesign
import ALStore
import SwiftUI
import UIKit
import UserNotifications

@main
struct AdventureLogApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel
    private let colorScheme = LaunchOptions.current.colorScheme

    init() {
        let model = AppModel.forLaunch()
        _model = State(initialValue: model)
        AppDelegate.model = model
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(ALColor.primary)
                .preferredColorScheme(colorScheme)
        }
        .backgroundTask(.appRefresh(AppModel.refreshTaskID)) { [model] in
            await model.backgroundRefresh()
        }
    }
}

/// Launch, for Core Location: a relaunch while recording has to start recording again before
/// launch finishes (Apple's "Supporting live updates in SwiftUI and Mac Catalyst apps").
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The app's model, set as the app starts, before launch finishes.
    static var model: AppModel?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Self.model?.resumeTrackingAfterLaunch()
        return true
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.phase {
        case .signedOut:
            SignInView()
        case .signedIn:
            MainView()
        }
    }
}

/// The signed-in app: Today, Trip, Map and Log.
struct MainView: View {
    enum AppTab: Hashable { case today, trip, map, log }

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = AppTab.today

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            Tab("Today", systemImage: "sun.max", value: AppTab.today) {
                TodayView()
            }
            Tab("Trip", systemImage: "map", value: AppTab.trip) {
                TripsView()
            }
            Tab("Map", systemImage: "mappin.and.ellipse", value: AppTab.map) {
                TripMapTab()
            }
            Tab("Log", systemImage: "point.topleft.down.to.point.bottomright.curvepath", value: AppTab.log) {
                LogView()
            }
        }
        .task { await model.loadTrips() }
        .task { await model.connectCompanion() }
        .task {
            model.registerForPushes()
            await model.watchLiveActivityTokens()
        }
        .task {
            // Pick up changes made on other phones while the app is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled else { return }
                await model.refreshOpenTrip()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NotificationPresenter.openReplan)) { _ in openPendingReplan() }
        .onAppear { openPendingReplan() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.becameActive()
            case .background: AppModel.scheduleBackgroundRefresh()
            default: break
            }
        }
        .alert("Couldn't sign out", isPresented: $model.showingSignOutError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.signOutError ?? "")
        }
    }

    /// The replan notification was tapped: Today, on that trip, with the sheet open.
    private func openPendingReplan() {
        guard let tripID = NotificationPresenter.pendingReplan else { return }
        NotificationPresenter.pendingReplan = nil
        model.selectedTripID = tripID
        model.replanRequest = tripID
        tab = .today
    }
}
