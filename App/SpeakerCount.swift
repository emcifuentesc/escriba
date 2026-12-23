import Observation
import SwiftUI

/// The choices of a "how many Speakers" picker: Automatic, or a number.
struct SpeakerCountOptions: View {
    /// Whether to spell out that **Me** comes on top of the number.
    let besidesMe: Bool

    var body: some View {
        Text("Automatic").tag(Int?.none)
        Divider()
        ForEach(1...10, id: \.self) { count in
            Text(besidesMe ? "\(count) and Me" : "\(count)").tag(Int?.some(count))
        }
    }
}

/// What the user can say about the files they choose to transcribe.
@MainActor @Observable
final class FileTranscriptionOptions {
    var speakerCount: Int?
}

/// Below the files in the Transcribe File panel.
struct FileTranscriptionOptionsView: View {
    @Bindable var options: FileTranscriptionOptions

    var body: some View {
        Picker("Number of Speakers:", selection: $options.speakerCount) { SpeakerCountOptions(besidesMe: false) }
            .fixedSize()
            .help("Optional. If you know how many people speak in each file, Escriba is less likely to take two of them for one")
            .padding()
    }
}
