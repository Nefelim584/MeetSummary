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
}
