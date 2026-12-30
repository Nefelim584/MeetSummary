import AppKit
import MeetingAppCore
import MeetingCore
import SwiftUI

struct SummaryView: View {
    @Bindable var detail: MeetingDetailModel
    @Bindable var app: AppModel
    @State private var checked: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Summary")
                        .font(.title3.bold())
                    ProviderBadge(profile: app.settings.provider)
                    Spacer()
                    Button {
                        app.copySelectedMarkdown()
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    Button {
                        app.enqueueProcessing()
                    } label: {
                        Label("Regenerate", systemImage: "arrow.clockwise")
                    }
                    .disabled(app.queue.isRunning)
                }

                if let summary = detail.summary {
                    if summary.fallback {
                        Label(
                            "Structured JSON failed; showing a raw fallback.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .foregroundStyle(.orange)
                    }
                    Text(summary.summary)
                        .textSelection(.enabled)

                    if !summary.decisions.isEmpty {
                        section("Decisions") {
                            ForEach(Array(summary.decisions.enumerated()), id: \.offset) { _, decision in
                                Label(decision, systemImage: "checkmark.seal")
                            }
                        }
                    }
                    if !summary.actionItems.isEmpty {
                        section("Action items") {
                            ForEach(Array(summary.actionItems.enumerated()), id: \.offset) { index, item in
                                actionRow(item, index: index)
                            }
                        }
                    }
                    if !summary.openQuestions.isEmpty {
                        section("Open questions") {
                            ForEach(Array(summary.openQuestions.enumerated()), id: \.offset) { _, question in
                                Label(question, systemImage: "questionmark.circle")
                            }
                        }
                    }
                    if !summary.warnings.isEmpty {
                        section("Warnings") {
                            ForEach(Array(summary.warnings.enumerated()), id: \.offset) { _, warning in
                                Label(warning, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    Text(
                        "\(summary.model) · \(summary.promptVersion) · "
                            + "\(summary.chunkCount) chunk(s) · "
                            + "\(Format.seconds(summary.wallTimeSeconds ?? 0))"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    ContentUnavailableView {
                        Label("No summary yet", systemImage: "text.quote")
                    } description: {
                        Text("Process this meeting to generate notes with the selected provider.")
                    } actions: {
                        Button("Process meeting") { app.enqueueProcessing() }
                            .disabled(app.queue.isRunning)
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(24)
        }
    }

    @ViewBuilder
    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            content()
        }
    }

    private func actionRow(_ item: SummaryActionItem, index: Int) -> some View {
        let key = "\(index)-\(item.text)-\(item.timestamp ?? "")"
        return Toggle(isOn: Binding(
            get: { checked.contains(key) },
            set: { value in
                if value { checked.insert(key) } else { checked.remove(key) }
            }
        )) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                HStack(spacing: 8) {
                    if let timestamp = item.timestamp {
                        Text(timestamp)
                            .font(.caption.monospacedDigit())
                    }
                    if let owner = item.owner {
                        Text("Owner: \(owner)")
                    }
                    if let due = item.due {
                        Text("Due: \(due)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
    }
}
