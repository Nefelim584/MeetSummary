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
        WindowGroup {
            ContentView()
        }
        .defaultSize(width: 780, height: 640)
    }
}
