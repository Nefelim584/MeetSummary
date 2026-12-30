import AppKit
import MeetingAppCore
import MeetingCore
import SwiftUI

struct MenuBarView: View {
    @State private var app = AppModel.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(app.recording.isRecording ? "Stop Recording" : "Start Recording") {
            if app.recording.isRecording {
                Task {
                    await app.recording.stopAndWait()
                    app.reloadMeetings()
                    if let id = app.recording.consumeFinishedMeetingID() ?? app.recording.lastMeeting?.id {
                        app.selectedMeetingID = id
                    }
                }
            } else {
                app.recording.start()
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])

        Divider()
        Button("Live Captions") {
            openWindow(id: "live-captions")
            NSApp.activate(ignoringOtherApps: true)
        }

        Divider()
        Text("Recent meetings")
        ForEach(app.meetings.prefix(5)) { meeting in
            Button(meeting.title) {
                app.selectedMeetingID = meeting.id
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        if app.meetings.isEmpty {
            Text("No meetings yet")
        }

        Divider()
        Button("Open MeetSummary") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SettingsLink {
            Text("Settings…")
        }
        Divider()
        Button("Quit MeetSummary") { NSApp.terminate(nil) }
    }
}
