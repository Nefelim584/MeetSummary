import AVFoundation

public enum MicrophoneAuthorization: String, Sendable, Codable, CaseIterable {
    case authorized
    case denied
    case restricted
    case notDetermined
    case unknown

    public var displayName: String {
        switch self {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not determined"
        case .unknown: return "unknown"
        }
    }
}

public enum MicrophonePermission {
    public static func current() -> MicrophoneAuthorization {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    /// Prompts when authorization has not been decided yet.
    public static func request() async -> MicrophoneAuthorization {
        let status = current()
        guard status == .notDetermined else { return status }

        let granted = await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
        return granted ? .authorized : .denied
    }
}
