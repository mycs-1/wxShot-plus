import CoreGraphics

enum AppPermissions {
    static var screenRecordingGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }
}
