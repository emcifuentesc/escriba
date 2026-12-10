import Foundation
import Metal

public enum ChipSupport: Equatable, Sendable {
    case supported
    case unsupported
    case unsupportedOverridden

    public init(gpuIsApple9OrLater: Bool, tryAnyway: Bool) {
        switch (gpuIsApple9OrLater, tryAnyway) {
        case (true, _): self = .supported
        case (false, false): self = .unsupported
        case (false, true): self = .unsupportedOverridden
        }
    }
}

/// Supported means M3 or later, which is the Metal `apple9` GPU family and up.
public struct ChipCheck {
    static let tryAnywayKey = "chipCheck.tryAnyway"

    private let gpuIsApple9OrLater: Bool
    private let defaults: UserDefaults

    public init(
        gpuIsApple9OrLater: Bool = ChipCheck.hostGPUIsApple9OrLater(),
        defaults: UserDefaults = .standard
    ) {
        self.gpuIsApple9OrLater = gpuIsApple9OrLater
        self.defaults = defaults
    }

    public var support: ChipSupport {
        ChipSupport(
            gpuIsApple9OrLater: gpuIsApple9OrLater,
            tryAnyway: defaults.bool(forKey: Self.tryAnywayKey)
        )
    }

    public func tryAnyway() {
        defaults.set(true, forKey: Self.tryAnywayKey)
    }

    public static func hostGPUIsApple9OrLater() -> Bool {
        MTLCreateSystemDefaultDevice()?.supportsFamily(.apple9) ?? false
    }
}
