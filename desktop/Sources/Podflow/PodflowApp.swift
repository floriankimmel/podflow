import SwiftUI

@main
struct PodflowApp: App {
    @StateObject private var settings = SettingsStore.shared
    @StateObject private var model = AppModel(
        settings: SettingsStore.shared,
        setup: Simulation.current?.claude ?? ClaudeSetup(),
        reporter: Simulation.current?.reporter ?? EventReporter())
    @StateObject private var updater = Updater()

    var body: some Scene {
        WindowGroup(Simulation.current == nil ? "Podflow" : "Podflow – Simulation") {
            MainView()
                .environmentObject(settings)
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 640)
                .task { if Simulation.current == nil { model.reportLaunch() } }
        }
        .windowStyle(.automatic)
        .commands { CheckForUpdatesCommand(updater: updater) }

        // Standard settings window: "Einstellungen…" in the app menu, ⌘,
        Settings {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(model)
        }
    }
}
