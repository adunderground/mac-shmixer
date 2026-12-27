import Foundation

/// macOS has no public call to ask about "System Audio Recording" permission, so this looks up the
/// system's own functions at run time. If they ever disappear we assume permission is granted.
enum AudioPermission {
    enum Status { case granted, denied, unknown }

    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW)

    static var status: Status {
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
        guard let symbol = dlsym(library, "TCCAccessPreflight") else { return .granted }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request(_ done: @escaping () -> Void) {
        typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
        guard let symbol = dlsym(library, "TCCAccessRequest") else { return done() }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { _ in DispatchQueue.main.async(execute: done) }
    }
}
