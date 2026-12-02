import MeetingCore
import SwiftUI

struct LiveCaptionView: View {
    @State private var app = AppModel.shared
    @State private var model = AppModel.shared.recording

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 460, minHeight: 360)
        .background(AppBackground())
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            AppMark(size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text("Live Captions")
                    .font(.title3.bold())
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
            }
            Spacer()
            if case .loading = model.liveStatus {
                ProgressView()
                    .controlSize(.small)
            }
            StatusPill(
                text: model.isRecording ? "Live" : "Idle",
                color: model.isRecording ? AppTheme.mint : .secondary
            )
        }
        .padding()
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private var content: some View {
        if model.liveSegments.isEmpty {
            ContentUnavailableView {
                Label("No live captions", systemImage: "captions.bubble")
            } description: {
                Text(emptyText)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(model.liveSegments) { segment in
                            row(segment)
                                .id(segment.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: model.liveSegments.last?.id) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func row(_ segment: LiveCaptionSegment) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Circle()
                    .fill(segment.track == .mic ? AppTheme.indigo : AppTheme.mint)
                    .frame(width: 7, height: 7)
                Text(segment.track == .mic ? "Me" : "Them")
                    .font(.caption.bold())
                    .foregroundStyle(segment.track == .mic ? AppTheme.indigo : AppTheme.mint)
                Text(timeString(segment.startTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(segment.text)
                .font(.body)
                .foregroundStyle(segment.isFinal ? .primary : .secondary)
                .italic(!segment.isFinal)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (segment.track == .mic ? AppTheme.indigo : AppTheme.mint).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    (segment.track == .mic ? AppTheme.indigo : AppTheme.mint).opacity(0.15)
                )
        )
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(metricsText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
            Spacer()
            if model.isRecording {
                Label("Recording", systemImage: "record.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private var statusText: String {
        switch model.liveStatus {
        case .disabled:
            return app.settings.liveCaptionsEnabled
                ? "Ready; start a recording."
                : "Off. Enable live captions in Settings."
        case .loading(let message):
            return message
        case .listening:
            return "Listening"
        case .paused(let reason):
            return "Paused: \(reason)"
        case .stopped:
            return "Stopped"
        case .failed(let message):
            return "Unavailable: \(message)"
        }
    }

    private var statusColor: Color {
        switch model.liveStatus {
        case .listening: return .green
        case .paused: return .orange
        case .failed: return .red
        case .loading: return .secondary
        default: return .secondary
        }
    }

    private var emptyText: String {
        switch model.liveStatus {
        case .failed(let message):
            return message
        case .loading:
            return "The live model is loading. Captions appear after the first window."
        case .listening:
            return "Listening for speech."
        case .paused(let reason):
            return "Paused: \(reason)."
        default:
            return app.settings.liveCaptionsEnabled
                ? "Start a recording to see live captions."
                : "Enable live captions in Settings → Live captions."
        }
    }

    private var metricsText: String {
        let metrics = model.liveMetrics
        return String(
            format: "RTF %.2f · latency %.1fs · dropped %d",
            metrics.realTimeFactor,
            metrics.lastChunkLatency,
            metrics.droppedSamples
        )
    }

    private func timeString(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
