import AppKit
import MeetingCore
import SwiftUI

@main
struct MeetingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var app = AppModel.shared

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
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About MeetSummary") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .applicationName: "MeetSummary",
                        .applicationVersion: AppInfo.version,
                        .version: AppInfo.build,
                        .credits: NSAttributedString(
                            string: "Local meeting intelligence for macOS.\n"
                                + "Audio stays on this Mac unless you export text to Notion."
                        ),
                    ])
                }
            }
        }

        MenuBarExtra(
            "MeetSummary",
            systemImage: app.recording.isRecording ? "record.circle" : "waveform"
        ) {
            MenuBarView()
        }
        .menuBarExtraStyle(.menu)

        Window("Live Captions", id: "live-captions") {
            LiveCaptionView()
        }
        .defaultSize(width: 520, height: 420)

        Settings {
            SettingsView()
        }
    }
}
