import EscribaCore
import SwiftUI

/// One of the speech models in Settings: what it's for, and buttons to download, use or delete it.
struct SpeechModelRow: View {
    let speechModel: SpeechModel
    @Environment(ModelState.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(speechModel.title)
                    Text(speechModel.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                actions
            }
            switch step {
            case .downloading(let percent):
                ProgressView(value: Double(percent), total: 100)
            case .failed(let message):
                Label("\(speechModel.title) couldn't be set up. \(message)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            case .preparing, nil:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var actions: some View {
        switch step {
        case .preparing:
            ProgressView().controlSize(.small)
            cancelButton
        case .downloading(let percent):
            Text("\(percent)%").monospacedDigit().foregroundStyle(.secondary)
            cancelButton
        case .failed, nil:
            if model.inUse == speechModel {
                Label("In use", systemImage: "checkmark").foregroundStyle(.secondary)
            } else {
                if stored != .none {
                    Button("Delete") { model.delete(speechModel) }
                        .help("Delete \(speechModel.title) from this Mac. You can download it again")
                }
                Button(useTitle) { model.use(speechModel) }
            }
        }
    }

    private var cancelButton: some View {
        Button("Cancel") { model.cancelSwitch() }
    }

    private var step: ModelState.Switch.Step? {
        model.switching.flatMap { $0.model == speechModel ? $0.step : nil }
    }

    private var stored: StoredModel { model.stored[speechModel] ?? .none }

    private var useTitle: String {
        switch stored {
        case .none: "Download (\(ModelState.downloadSize(of: speechModel).formatted(.byteCount(style: .file))))"
        case .partial: "Resume Download"
        case .complete: "Use"
        }
    }
}

private extension SpeechModel {
    var title: String {
        switch self {
        case .nano: "Standard"
        case .large: "High Accuracy"
        }
    }

    var explanation: String {
        switch self {
        case .nano: "Fast and light. Good for clear speech."
        case .large: "Fewer mistakes, most of all in meetings and when you mix languages. Slower, and uses about 2 GB of memory while Escriba runs."
        }
    }
}
