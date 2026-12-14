import AppKit
import EscribaCore
import SwiftUI

/// The Settings tab that asks for what Escriba needs. Opens on its own at first launch.
struct PermissionsSettingsTab: View {
    let permissions: PermissionCenter

    var body: some View {
        Form {
            Section {
                ForEach(Permission.allCases, id: \.self) { permission in
                    PermissionRow(permission: permission, status: permissions.status(of: permission)) {
                        Task { await permissions.request(permission) }
                    }
                }
            } footer: {
                if permissions.allGranted {
                    HStack {
                        Label("You're all set. Escriba has everything it needs.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Spacer()
                        Button("Done") { NSApp.keyWindow?.performClose(nil) }
                            .keyboardShortcut(.defaultAction)
                    }
                } else {
                    Text("Escriba needs these to hear and type for you. Everything stays on this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { permissions.markSetupSeen() }
        // macOS doesn't tell apps when a switch changes in System Settings, so check while this tab shows.
        .task {
            while !Task.isCancelled {
                permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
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
