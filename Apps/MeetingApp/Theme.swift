import AppKit
import SwiftUI

enum AppTheme {
    static let indigo = Color(hex: "#6C5CE7")
    static let cyan = Color(hex: "#00B8D9")
    static let mint = Color(hex: "#2ED573")
    static let coral = Color(hex: "#FF6B6B")
    static let amber = Color(hex: "#FFB84D")
    static let violet = Color(hex: "#A55EEA")

    static let accent = LinearGradient(
        colors: [indigo, cyan],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let warm = LinearGradient(
        colors: [coral, amber],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static func statusColor(for processingStatus: String) -> Color {
        switch processingStatus {
        case "exported": return mint
        case "summarized": return cyan
        case "diarized": return indigo
        case "transcribed": return violet
        case "failed": return coral
        default: return .secondary
        }
    }

    static func card<Content: View>(
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        content()
            .padding(14)
            .background(
                .regularMaterial,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            )
    }
}

struct AppBackground: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(
                colors: [
                    AppTheme.indigo.opacity(0.16),
                    AppTheme.cyan.opacity(0.09),
                    Color.clear,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [AppTheme.coral.opacity(0.10), Color.clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 520
            )
        }
        .ignoresSafeArea()
    }
}

struct AppMark: View {
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(AppTheme.accent)
            Image(systemName: "waveform")
                .font(.system(size: size * 0.44, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: AppTheme.indigo.opacity(0.35), radius: size * 0.22, y: size * 0.10)
    }
}

struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.bold())
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.22)))
    }
}
