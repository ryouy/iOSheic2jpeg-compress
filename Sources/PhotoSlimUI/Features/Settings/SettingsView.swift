import SwiftUI
import PhotoSlimCore

struct SettingsView: View {
    @EnvironmentObject var env: AppEnvironment
    @ObservedObject var defaults: DefaultsStore
    @State private var auth: AuthorizationState = .notDetermined
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(loc("settings.permission")) { Text(loc("auth.\(auth.rawValue)")).foregroundStyle(.secondary) }
                    if auth == .limited { Button(loc("limited.add")) { presentLimitedPicker() } }
                    if auth == .denied || auth == .limited { Button(loc("permission.openSettings")) { openSystemSettings() } }
                    if auth == .notDetermined { Button(loc("permission.request")) { Task { auth = await env.library.requestAuthorization() } } }
                } header: { Text(loc("settings.photosAccess")) }

                Section {
                    Picker(loc("settings.language"), selection: $defaults.language) {
                        ForEach(AppLanguage.allCases) { Text($0.displayName).tag($0) }
                    }
                } header: { Text(loc("settings.languageHeader")) }

                BasicSettingsSection(s: $defaults.settings)
                Section { DisclosureGroup(loc("sheet.advanced")) { AdvancedSettingsSections(s: $defaults.settings) } }
                Section { Toggle(loc("settings.keepAwake"), isOn: $defaults.keepScreenAwake) } footer: { Text(loc("settings.keepAwakeNote")) }

                Section(loc("settings.privacy")) {
                    Text(loc("privacy.body")).font(.footnote)
                }
                Section {
                    Button(loc("settings.clearHistory"), role: .destructive) { confirmClear = true }
                    Button(loc("settings.clearCache")) { Task { await env.sizeCache.clear(); env.workspace.removeAll(); env.outputs.removeAll() } }
                } header: { Text(loc("settings.data")) } footer: { Text(loc("settings.dataNote")) }
            }
            .navigationTitle(loc("tab.settings"))
            .alert(loc("settings.clearHistoryConfirm"), isPresented: $confirmClear) {
                Button(loc("settings.clearHistory"), role: .destructive) { Task { await env.store.deleteAll(); env.outputs.removeAll() } }
                Button(loc("action.cancel"), role: .cancel) {}
            }
        }
        .task {
            auth = env.library.authorization
            for await _ in env.library.changes() { auth = env.library.authorization }
        }
    }
}
