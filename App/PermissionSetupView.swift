import AppKit
import EscribaCore
import SwiftUI

struct PermissionSetupView: View {
    static let windowID = "permissions"

    let permissions: PermissionCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set Up Escriba")
                    .font(.title2.bold())
                Text("Escriba needs a few permissions to hear and type for you. Everything stays on this Mac.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(Permission.allCases, id: \.self) { permission in
                PermissionRow(permission: permission, status: permissions.status(of: permission)) {
                    Task { await permissions.request(permission) }
                }
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 540)
        .onAppear {
            permissions.markSetupSeen()
            NSApp.activate()
        }
    }
}

private struct PermissionRow: View {
    let permission: Permission
    let status: PermissionStatus
    let request: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: permission.symbolName)
                .font(.title2)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(permission.title)
                    .font(.headline)
                Text(permission.explanation)
                    .foregroundStyle(.secondary)
                Text("Needed for \(permission.enabledFeatures.map(\.title).formatted(.list(type: .and))).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if status == .denied {
                    Text("Not allowed. Open System Settings and turn on Escriba in the list.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            Spacer()

            switch status {
            case .granted:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .notDetermined:
                Button("Allow", action: request)
            case .denied:
                Button("Open System Settings") { openURL(permission.settingsURL) }
            }
        }
    }
}

extension Feature {
    var title: String {
        switch self {
        case .dictation: "Dictation"
        case .liveSession: "Live Session"
        }
    }
}

extension Permission {
    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .systemAudio: "System Audio"
        case .accessibility: "Accessibility"
        }
    }

    var symbolName: String {
        switch self {
        case .microphone: "mic"
        case .systemAudio: "speaker.wave.2"
        case .accessibility: "keyboard"
        }
    }

    var explanation: String {
        switch self {
        case .microphone: "Hears what you say when you dictate, and your side of a meeting."
        case .systemAudio: "Records the meeting app's audio, so the other people are transcribed too."
        case .accessibility: "Types dictated text at the cursor in whatever app you're using."
        }
    }
}
