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
    static let serviceName = "kTCCServiceAudioCapture"

    public static func current() -> SystemAudioAuthorization {
        preflight(using: tcc.preflight)
    }

    /// Shows the system prompt when the app has not been decided yet. A denied
    /// app must be enabled in System Settings; TCC does not re-prompt it.
    @discardableResult
    public static func request() async -> SystemAudioAuthorization {
        await request(currentStatus: current(), using: tcc.request)
    }

    static func preflight(using spi: Preflight?) -> SystemAudioAuthorization {
        guard let spi else { return .unavailable }
        switch spi(serviceName as CFString, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .notDetermined
        }
    }

    static func request(
        currentStatus: SystemAudioAuthorization,
        using spi: Request?
    ) async -> SystemAudioAuthorization {
        guard currentStatus == .notDetermined else { return currentStatus }
        guard let spi else { return .unavailable }

        let granted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = OneShotContinuation(continuation)
            spi(serviceName as CFString, nil) { rawGranted in
                gate.resume(returning: rawGranted != 0)
            }
        }
        return granted ? .authorized : .denied
    }

    // TCCAccessPreflight returns a 32-bit C int (TCCAccessPreflightResult).
    typealias Preflight = @convention(c) (CFString, CFDictionary?) -> CInt
    // TCCAccessRequest accepts an ObjC block receiving CoreFoundation Boolean (UInt8).
    typealias RequestCallback = @convention(block) (UInt8) -> Void
    typealias Request = @convention(c) (
        CFString,
        CFDictionary?,
        RequestCallback
    ) -> Void

    private final class OneShotContinuation: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?

        init(_ continuation: CheckedContinuation<Bool, Never>) {
            self.continuation = continuation
        }

        func resume(returning value: Bool) {
            let pending: CheckedContinuation<Bool, Never>? = lock.withLock {
                let current = continuation
                continuation = nil
                return current
            }
            pending?.resume(returning: value)
        }
    }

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
