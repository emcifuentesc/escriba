import EscribaCore
import SwiftUI

/// Whether Transcripts are summarized as soon as Finalize finishes them.
struct SummarySettingsSection: View {
    @AppStorage(SummaryFeature.automaticKey) private var automatic = false
    private let unavailability = AppleSummaryModel().unavailability

    var body: some View {
        Section("Summaries") {
            Toggle("Summarize each Transcript after Finalize", isOn: $automatic)
            if let unavailability {
                Label(unavailability.explanation, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text("Summaries are written by Apple's on-device language model. Nothing leaves your Mac. Any Transcript can also be summarized from its toolbar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
