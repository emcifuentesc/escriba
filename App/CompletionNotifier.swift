import EscribaCore
import Foundation
import os
@preconcurrency import UserNotifications

/// Tells the user a File Transcription finished while the Library window was out of sight. Clicking the
/// notification opens that Transcript.
@MainActor
final class CompletionNotifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: (Transcript.ID) -> Void = { _ in }

    private let center = UNUserNotificationCenter.current()
    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "notifications")

    override init() {
        super.init()
        center.delegate = self
    }

    func notifyFinished(_ transcript: Transcript) {
        let content = UNMutableNotificationContent()
        content.title = "Transcript Ready"
        content.body = transcript.title
        content.sound = .default
        content.userInfo = ["transcript": transcript.id.uuidString]
        let request = UNNotificationRequest(identifier: transcript.id.uuidString, content: content, trigger: nil)
        Task {
            do {
                // Asks only the first time; afterwards it returns the user's answer.
                guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
                try await center.add(request)
            } catch {
                Self.log.error("Can't post a notification: \(error, privacy: .public)")
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = (response.notification.request.content.userInfo["transcript"] as? String).flatMap(UUID.init) else { return }
        await MainActor.run { onOpen(id) }
    }
}
