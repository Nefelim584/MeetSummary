import AppKit
import MeetingCore
import Observation
import SwiftUI

struct DoctorView: View {
    @State private var model = DoctorViewModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .task { await model.run() }
        .frame(minWidth: 720, minHeight: 560)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("MeetSummary Doctor")
                    .font(.title2.bold())
                Text(AppModel.shared.settings.privacyDescription)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.isRunning {
                ProgressView()
                    .controlSize(.small)
            }
            Button("Run checks") {
                Task { await model.run() }
            }
            .disabled(model.isRunning)
        }
        .padding()
    }

    @ViewBuilder
    private var content: some View {
        if let error = model.configurationError {
            ContentUnavailableView("Provider configuration", systemImage: "exclamationmark.triangle",
                                   description: Text(error))
        } else if let report = model.report {
            List(report.checks) { check in
                DoctorCheckRow(check: check)
            }
            .listStyle(.inset)
        } else if model.isRunning {
            ProgressView("Running checks…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "No results",
                systemImage: "stethoscope",
                description: Text("Run the checks to inspect this Mac.")
            )
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let report = model.report {
                let skippedText = report.summary.skipped > 0
                    ? " · \(report.summary.skipped) skipped"
                    : ""
                Text(
                    "\(report.summary.passed) passed · "
                        + "\(report.summary.warnings) warnings · "
                        + "\(report.summary.failed) failed\(skippedText)"
                )
                .font(.callout)
                Spacer()
            } else {
                Spacer()
            }
            Button("Microphone Settings") {
                AppPlatformAdapter.openPrivacy("Privacy_Microphone")
            }
            Button("System Audio Settings") {
                AppPlatformAdapter.openPrivacy("Privacy_ScreenCapture")
            }
            Button("Open Logs") {
                AppModel.shared.openLogs()
            }
        }
        .padding()
    }
}

@MainActor
@Observable
final class DoctorViewModel {
    private(set) var report: DoctorReport?
    private(set) var isRunning = false
    private(set) var configurationError: String?

    func run() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        configurationError = nil
        do {
            let activeConfig = try AppModel.shared.effectiveConfig()
            report = await Doctor(context: .live(appConfig: activeConfig)).run()
        } catch {
            report = nil
            configurationError = error.localizedDescription
        }
    }
}

private struct DoctorCheckRow: View {
    let check: DoctorCheck

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(check.title)
                    .font(.headline)
                Text(check.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let remediation = check.remediation {
                    Text(remediation)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private var iconName: String {
        switch check.status {
        case .pass: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        case .skipped: return "minus.circle"
        }
    }

    private var iconColor: Color {
        switch check.status {
        case .pass: return .green
        case .warn: return .orange
        case .fail: return .red
        case .skipped: return .gray
        }
    }
}
