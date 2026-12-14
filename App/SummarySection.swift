import EscribaCore
import SwiftUI

/// A Transcript's Summary above its Utterances: streamed in while the model writes it, then the saved one. Shows why
/// when it couldn't be written.
struct SummarySection: View {
    let transcript: Transcript
    @Environment(LibraryModel.self) private var library

    private var run: SummaryFeature.Run? { library.summaries.runs[transcript.id] }

    var body: some View {
        switch run {
        case .reading(let part, let count):
            ProgressView("Reading part \(part) of \(count) of this long Transcript…", value: Double(part - 1), total: Double(count))
        case .writing(let partial):
            VStack(alignment: .leading, spacing: 8) {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
                if let partial { SummaryText(summary: partial) }
            }
        case .failed(let reason):
            HStack(alignment: .firstTextBaseline) {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Spacer()
                Button("Dismiss") { library.summaries.dismissFailure(transcript.id) }
                    .controlSize(.small)
            }
        case nil:
            if let summary = transcript.summary { SummaryText(summary: summary) }
        }
    }
}

private struct SummaryText: View {
    let summary: Summary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Summary").font(.headline)
            if !summary.overview.isEmpty { Text(summary.overview) }
            if !summary.keyPoints.isEmpty {
                list("Key points", summary.keyPoints.map { Text($0) })
            }
            if !summary.actionItems.isEmpty {
                list("Action items", summary.actionItems.map { item in
                    item.owner.map { Text(item.task) + Text(" · \($0)").foregroundStyle(.secondary) } ?? Text(item.task)
                })
            }
        }
        .textSelection(.enabled)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func list(_ title: String, _ rows: [Text]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.bold()).foregroundStyle(.secondary)
            ForEach(rows.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    rows[index]
                }
            }
        }
    }
}
