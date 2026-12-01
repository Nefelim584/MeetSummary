import MeetingCore
import SwiftUI

@main
struct MeetingApp: App {
    init() {
        let config = AppConfig.live()
        Logging.bootstrap(paths: config.paths)
        Log.info(.app, "app launched")
    }

    var body: some Scene {
        WindowGroup {
            DoctorView()
        }
        .defaultSize(width: 760, height: 620)
    }
}
