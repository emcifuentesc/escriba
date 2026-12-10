import ApplicationServices
import AVFAudio
import Foundation

extension PermissionStatus {
    /// Accessibility has no "denied" state of its own: once Escriba has shown the system prompt,
    /// an untrusted process means the user has not switched it on in System Settings.
    init(accessibilityTrusted: Bool, prompted: Bool) {
        switch (accessibilityTrusted, prompted) {
        case (true, _): self = .granted
        case (false, false): self = .notDetermined
        case (false, true): self = .denied
        }
    }

    init(tccPreflightResult: Int) {
        switch tccPreflightResult {
        case 0: self = .granted
        case 1: self = .denied
        default: self = .notDetermined
        }
    }
}

/// System audio capture (Core Audio process taps) has no public authorization API, so its
/// status comes from the TCC framework's `kTCCServiceAudioCapture` service.
public struct SystemPermissionProvider: PermissionProvider {
    static let accessibilityPromptedKey = "permissions.accessibilityPrompted"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func status(of permission: Permission) -> PermissionStatus {
        switch permission {
        case .microphone:
            switch AVAudioApplication.shared.recordPermission {
            case .granted: .granted
            case .denied: .denied
            default: .notDetermined
            }
        case .systemAudio:
            AudioCaptureTCC.preflight().map(PermissionStatus.init(tccPreflightResult:)) ?? .notDetermined
        case .accessibility:
            PermissionStatus(
                accessibilityTrusted: AXIsProcessTrusted(),
                prompted: defaults.bool(forKey: Self.accessibilityPromptedKey)
            )
        }
    }

    public func request(_ permission: Permission) async -> PermissionStatus {
        switch permission {
        case .microphone:
            _ = await AVAudioApplication.requestRecordPermission()
        case .systemAudio:
            guard await AudioCaptureTCC.request() != nil else { return .denied }
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            defaults.set(true, forKey: Self.accessibilityPromptedKey)
        }
        return status(of: permission)
    }
}

private enum AudioCaptureTCC {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let service = "kTCCServiceAudioCapture"

    static func preflight() -> Int? {
        guard let symbol = symbol(named: "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(symbol, to: Preflight.self)(service as CFString, nil)
    }

    static func request() async -> Bool? {
        guard let symbol = symbol(named: "TCCAccessRequest") else { return nil }
        let request = unsafeBitCast(symbol, to: Request.self)
        return await withCheckedContinuation { continuation in
            request(service as CFString, nil) { continuation.resume(returning: $0) }
        }
    }

    private static func symbol(named name: String) -> UnsafeMutableRawPointer? {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW) else {
            return nil
        }
        return dlsym(handle, name)
    }
}
