import AppKit
import Foundation
import UniformTypeIdentifiers

/// Isolates AppKit modal dialogs, pasteboard, and workspace side effects from
/// observable state in `AppModel`.
@MainActor
enum AppPlatformAdapter {
    static func confirm(
        title: String,
        message: String,
        confirmButtonTitle: String,
        style: NSAlert.Style = .warning
    ) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = style
        alert.addButton(withTitle: confirmButtonTitle)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    enum ProcessingCancellation { case stop, discard, resume }

    static func confirmProcessingCancellation() -> ProcessingCancellation {
        let alert = NSAlert()
        alert.messageText = "Cancel processing?"
        alert.informativeText = "Stopping leaves any remaining audio under its retention policy. "
            + "Discarding also deletes it now and prevents retrying transcription."
        alert.addButton(withTitle: "Stop processing")
        alert.addButton(withTitle: "Continue processing")
        alert.addButton(withTitle: "Stop and discard audio").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .stop
        case .alertThirdButtonReturn: return .discard
        default: return .resume
        }
    }

    static func chooseZipDestination(title: String, defaultName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.zip]
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @discardableResult
    static func openURL(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    static func openPrivacy(_ pane: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    @discardableResult
    static func openNotion() -> Bool {
        guard let url = URL(string: "notion://") else { return false }
        return NSWorkspace.shared.open(url)
    }
}
