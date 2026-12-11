import Foundation

/// The most recent **Dictations**' text, newest first, kept in memory only.
public struct DictationHistory: Equatable, Sendable {
    public static let limit = 20

    public private(set) var entries: [String] = []

    public init() {}

    public mutating func record(_ text: String) {
        entries.insert(text, at: 0)
        if entries.count > Self.limit {
            entries.removeLast(entries.count - Self.limit)
        }
    }
}
