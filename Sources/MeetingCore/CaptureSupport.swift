import Foundation

protocol AudioCapturing: AnyObject {
    var firstHostTime: UInt64? { get }
    var frameCount: Int64 { get }
    var sampleRate: Double { get }
    var channelCount: Int { get }
    func start() throws
    func stop()
    func finish() throws
}

struct CaptureCallbacks: Sendable {
    let level: @Sendable (Float) -> Void
    let interruption: @Sendable (String) -> Void
    let samples: (@Sendable ([Float]) -> Void)?
}

typealias CaptureFactory = @Sendable (
    URL,
    CaptureCallbacks
) throws -> any AudioCapturing

public enum AudioCaptureError: Error, LocalizedError, Sendable, Equatable {
    case microphoneUnavailable
    case converterUnavailable
    case tapCreationFailed(OSStatus)
    case tapUIDUnavailable(OSStatus)
    case tapFormatUnavailable(OSStatus)
    case unsupportedTapFormat(String)
    case aggregateCreationFailed(OSStatus)
    case ioProcCreationFailed(OSStatus)
    case deviceStartFailed(OSStatus)
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphoneUnavailable:
            return "No microphone input is available."
        case .converterUnavailable:
            return "Could not create the microphone 48 kHz converter."
        case .tapCreationFailed(let status):
            return "Could not create the system-audio tap (OSStatus \(status)). "
                + "Enable Screen & System Audio Recording for MeetSummary in System Settings."
        case .tapUIDUnavailable(let status):
            return "Could not read the system-audio tap UID (OSStatus \(status))."
        case .tapFormatUnavailable(let status):
            return "Could not read the system-audio tap format (OSStatus \(status))."
        case .unsupportedTapFormat(let format):
            return "Unsupported system-audio format: \(format). Expected 48 kHz PCM."
        case .aggregateCreationFailed(let status):
            return "Could not create the system-audio aggregate device (OSStatus \(status))."
        case .ioProcCreationFailed(let status):
            return "Could not create the system-audio IOProc (OSStatus \(status))."
        case .deviceStartFailed(let status):
            return "Could not start the system-audio device (OSStatus \(status))."
        case .captureFailed(let message):
            return "Audio capture failed: \(message)"
        }
    }
}
