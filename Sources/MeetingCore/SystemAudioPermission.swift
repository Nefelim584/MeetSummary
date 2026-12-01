import CoreGraphics

public enum SystemAudioPermission {
    public static var isGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Prompts once. A previously denied process must be enabled manually in
    /// System Settings → Privacy & Security → Screen & System Audio Recording.
    @discardableResult
    public static func request() -> Bool {
        CGRequestScreenCaptureAccess()
    }
}
