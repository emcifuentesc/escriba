import Foundation

/// A launch with `-LibraryStorePath` is a trial run: a test copy next to the user's own Escriba. It never arms the
/// global Dictation or language shortcuts, so a key press meant for the real app can't make it record or type.
enum TrialRun {
    static let isActive = UserDefaults.standard.string(forKey: "LibraryStorePath") != nil
}
