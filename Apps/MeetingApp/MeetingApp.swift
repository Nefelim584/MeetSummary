import MeetingCore
import SwiftUI

@main
struct MeetingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        Log.info(.app, "app launched")
    }

    var body: some Scene {
        WindowGroup("MeetSummary", id: "main") {
            ContentView()
        }
        .defaultSize(width: 1_100, height: 720)

        MenuBarExtra("MeetSummary", systemImage: "waveform") {
            MenuBarView()
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
        }
    }
}
