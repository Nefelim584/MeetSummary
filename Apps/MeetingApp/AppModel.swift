import Foundation
import MeetingCore

@MainActor
final class AppModel {
    static let shared = AppModel()

    let config: AppConfig
    let session: RecordingSession
    let recording: RecordingViewModel
    let library: MeetingLibrary?

    private init() {
        let config = AppConfig.live()
        self.config = config
        let session = RecordingSession(paths: config.paths)
        self.session = session
        self.recording = RecordingViewModel(session: session)
        let library = try? MeetingLibrary(paths: config.paths)
        try? library?.syncFromDisk(recordingsDirectory: config.paths.recordings)
        self.library = library
    }
}
