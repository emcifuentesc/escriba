import Foundation
import Observation

public enum Feature: CaseIterable, Sendable {
    case dictation
    case liveSession

    public var requiredPermissions: [Permission] {
        Permission.allCases.filter { $0.enabledFeatures.contains(self) }
    }
}

public enum Permission: CaseIterable, Sendable {
    case microphone
    case systemAudio
    case accessibility

    public var enabledFeatures: [Feature] {
        switch self {
        case .microphone: [.dictation, .liveSession]
        case .systemAudio: [.liveSession]
        case .accessibility: [.dictation]
        }
    }

    public var settingsURL: URL {
        let anchor = switch self {
        case .microphone: "Privacy_Microphone"
        case .systemAudio: "Privacy_AudioCapture"
        case .accessibility: "Privacy_Accessibility"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

public enum PermissionStatus: Equatable, Sendable {
    case notDetermined
    case granted
    case denied
}

@MainActor
public protocol PermissionProvider {
    func status(of permission: Permission) -> PermissionStatus
    func request(_ permission: Permission) async -> PermissionStatus
}

@MainActor
@Observable
public final class PermissionCenter {
    static let setupSeenKey = "permissions.setupSeen"

    public private(set) var statuses: [Permission: PermissionStatus]
    private let provider: any PermissionProvider
    private let defaults: UserDefaults

    public init(provider: any PermissionProvider, defaults: UserDefaults = .standard) {
        self.provider = provider
        self.defaults = defaults
        statuses = Self.read(from: provider)
    }

    public func status(of permission: Permission) -> PermissionStatus {
        statuses[permission] ?? .notDetermined
    }

    public func missingPermissions(for feature: Feature) -> [Permission] {
        feature.requiredPermissions.filter { status(of: $0) != .granted }
    }

    public var needsSetupOnLaunch: Bool {
        !defaults.bool(forKey: Self.setupSeenKey) && statuses.values.contains { $0 != .granted }
    }

    public func markSetupSeen() {
        defaults.set(true, forKey: Self.setupSeenKey)
    }

    public var allGranted: Bool {
        Permission.allCases.allSatisfy { status(of: $0) == .granted }
    }

    /// Reads every status again. Observers hear about it only when one changed, so this can run on a timer.
    public func refresh() {
        let read = Self.read(from: provider)
        if read != statuses { statuses = read }
    }

    public func request(_ permission: Permission) async {
        statuses[permission] = await provider.request(permission)
    }

    private static func read(from provider: any PermissionProvider) -> [Permission: PermissionStatus] {
        Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, provider.status(of: $0)) })
    }
}
