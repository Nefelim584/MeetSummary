import Foundation

public enum SystemAudioAuthorization: String, Sendable, Codable, CaseIterable {
    case authorized
    case denied
    case notDetermined
    case unavailable

    public var displayName: String {
        switch self {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .notDetermined: return "not determined"
        case .unavailable: return "unavailable"
        }
    }
}

/// System-audio capture is gated by `kTCCServiceAudioCapture`, a different
/// service from Screen Recording. macOS exposes no public preflight or request
/// API for it: the system prompts when the first aggregate-device IOProc that
/// contains a tap is created.
///
/// Resolve the private TCC SPI when present so onboarding and diagnostics can
/// report the real state. If the SPI disappears, return `.unavailable` and let
/// the capture path prompt instead of blocking recording.
public enum SystemAudioPermission {
    public static func current() -> SystemAudioAuthorization {
        guard let preflight = tcc.preflight else { return .unavailable }
        switch preflight("kTCCServiceAudioCapture" as CFString, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .notDetermined
        }
    }

    /// Shows the system prompt when the app has not been decided yet. A denied
    /// app must be enabled in System Settings; TCC does not re-prompt it.
    @discardableResult
    public static func request() async -> SystemAudioAuthorization {
        let status = current()
        guard status == .notDetermined else { return status }
        guard let request = tcc.request else { return .unavailable }

        let granted = await withCheckedContinuation { continuation in
            request("kTCCServiceAudioCapture" as CFString, nil) { granted in
                continuation.resume(returning: granted)
            }
        }
        return granted ? .authorized : .denied
    }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (
        CFString,
        CFDictionary?,
        @escaping (Bool) -> Void
    ) -> Void

    private struct TCC: @unchecked Sendable {
        private let handle: UnsafeMutableRawPointer?

        init() {
            handle = dlopen(
                "/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC",
                RTLD_NOW
            )
        }

        var preflight: Preflight? {
            guard let handle, let symbol = dlsym(handle, "TCCAccessPreflight") else {
                return nil
            }
            return unsafeBitCast(symbol, to: Preflight.self)
        }

        var request: Request? {
            guard let handle, let symbol = dlsym(handle, "TCCAccessRequest") else {
                return nil
            }
            return unsafeBitCast(symbol, to: Request.self)
        }
    }

    private static let tcc = TCC()
}
