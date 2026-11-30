import SwiftUI
import PhotoSlimCore

public struct RootView: View {
    @StateObject private var env: AppEnvironment
    @Environment(\.scenePhase) private var scenePhase

    public init(environment: @autoclosure @escaping () -> AppEnvironment) {
        _env = StateObject(wrappedValue: environment())
    }

    public var body: some View {
        RootContent(env: env, coordinator: env.coordinator)
            .environmentObject(env)
            .onChange(of: scenePhase) { _, phase in
                // 背景移行時は安全に停止し、復帰後に再開できる状態にする(長時間のバックグラウンド圧縮は保証しない)
                if phase == .background { env.coordinator.pauseForBackground() }
            }
    }
}

private struct RootContent: View {
    let env: AppEnvironment
    @ObservedObject var coordinator: JobCoordinator

    var body: some View {
        TabView {
            LibraryView(env: env)
                .tabItem { Label(loc("tab.library"), systemImage: "photo.on.rectangle") }
            HistoryView(coordinator: coordinator)
                .tabItem { Label(loc("tab.history"), systemImage: "clock.arrow.circlepath") }
            SettingsView(defaults: env.defaults)
                .tabItem { Label(loc("tab.settings"), systemImage: "gearshape") }
        }
        .sheet(isPresented: $coordinator.isPresented) { JobSheet(coordinator: coordinator).environmentObject(env) }
    }
}
