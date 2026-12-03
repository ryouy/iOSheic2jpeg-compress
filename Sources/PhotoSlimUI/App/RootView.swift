import SwiftUI
import PhotoSlimCore

public struct RootView: View {
    @StateObject private var env: AppEnvironment
    @Environment(\.scenePhase) private var scenePhase

    public init(environment: @autoclosure @escaping () -> AppEnvironment) {
        _env = StateObject(wrappedValue: environment())
    }

    public var body: some View {
        RootContent(env: env, coordinator: env.coordinator, defaults: env.defaults)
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
    @ObservedObject var defaults: DefaultsStore
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            LibraryView(env: env)
                .tabItem { Label(loc("tab.library"), systemImage: "photo.on.rectangle") }.tag(0)
            HistoryView(coordinator: coordinator)
                .tabItem { Label(loc("tab.history"), systemImage: "clock.arrow.circlepath") }.tag(1)
            SettingsView(defaults: env.defaults)
                .tabItem { Label(loc("tab.settings"), systemImage: "gearshape") }.tag(2)
        }
        // 言語を切り替えたら画面全体を作り直して全文言を更新する(タブ位置は保持)
        .id(defaults.language)
        .environment(\.locale, defaults.language == .system ? .current : Locale(identifier: defaults.language.rawValue))
        .sheet(isPresented: $coordinator.isPresented) { JobSheet(coordinator: coordinator).environmentObject(env) }
    }
}
