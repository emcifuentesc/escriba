import AppIntents
import CoreTransferable
import EscribaCore
import UniformTypeIdentifiers

/// Hands the intents the app's live objects, so Shortcuts, Spotlight and Siri go through the same Library, Queue and
/// Live Session as the menus.
enum ShortcutsDependencies {
    @MainActor static func register(_ app: AppDelegate) {
        let (library, liveSession, model, language) = (app.library, app.liveSession, app.modelState, app.language)
        AppDependencyManager.shared.add(dependency: library)
        AppDependencyManager.shared.add(dependency: liveSession)
        AppDependencyManager.shared.add(dependency: model)
        AppDependencyManager.shared.add(dependency: language)
    }
}

// MARK: - Transcripts

struct TranscriptEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Transcript"
    static let defaultQuery = TranscriptEntityQuery()

    let id: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Text") var text: String
    @Property(title: "Created") var createdAt: Date

    init(_ transcript: Transcript) {
        id = transcript.id
        title = transcript.title
        text = Exporter.export(transcript, format: .plainText)
        createdAt = transcript.createdAt
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(createdAt.formatted(date: .abbreviated, time: .shortened))")
    }
}

/// Passed where Shortcuts wants text, a Transcript is its text.
extension TranscriptEntity: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.text)
    }
}

struct TranscriptEntityQuery: EntityStringQuery {
    @Dependency private var library: LibraryModel

    @MainActor func entities(for identifiers: [UUID]) async throws -> [TranscriptEntity] {
        TranscriptPicker(library.transcripts).transcripts(for: identifiers).map(TranscriptEntity.init)
    }

    @MainActor func entities(matching string: String) async throws -> [TranscriptEntity] {
        TranscriptPicker(library.transcripts).matching(string).map(TranscriptEntity.init)
    }

    @MainActor func suggestedEntities() async throws -> [TranscriptEntity] {
        TranscriptPicker(library.transcripts).newestFirst.map(TranscriptEntity.init)
    }
}

/// `ExportFormat` for Shortcuts, whose metadata only reads enums declared in the app itself.
enum ExportFormatOption: String, AppEnum {
    case markdown, plainText, srt, vtt, json

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Export Format"
    static let caseDisplayRepresentations: [ExportFormatOption: DisplayRepresentation] = [
        .markdown: "Markdown",
        .plainText: "Plain Text",
        .srt: "SubRip Subtitles (SRT)",
        .vtt: "WebVTT Subtitles (VTT)",
        .json: "JSON",
    ]

    var format: ExportFormat {
        switch self {
        case .markdown: .markdown
        case .plainText: .plainText
        case .srt: .srt
        case .vtt: .vtt
        case .json: .json
        }
    }
}

// MARK: - Source Apps

struct SourceAppEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Source App"
    static let defaultQuery = SourceAppQuery()

    /// `SourceApp.reference`: the bundle ID, so a Shortcut keeps naming the app across launches.
    let id: String
    @Property(title: "Name") var name: String
    let isPlaying: Bool

    init(_ app: SourceApp) {
        id = app.reference
        isPlaying = app.isPlaying
        name = app.name
    }

    var displayRepresentation: DisplayRepresentation {
        isPlaying ? DisplayRepresentation(title: "\(name)", subtitle: "Playing sound") : DisplayRepresentation(title: "\(name)")
    }
}

struct SourceAppQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [SourceAppEntity] {
        let running = SourceAppCatalog.running()
        return identifiers.compactMap { SourceAppCatalog.app($0, in: running) }.map(SourceAppEntity.init)
    }

    func suggestedEntities() async throws -> [SourceAppEntity] {
        SourceAppCatalog.running().map(SourceAppEntity.init)
    }
}

// MARK: - Intents

struct TranscribeFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Transcribe File"
    static let description = IntentDescription(
        "Adds an audio or video file to Escriba's Queue and returns its Transcript once it's done.",
        categoryName: "File Transcription"
    )

    @Parameter(title: "File", supportedContentTypes: [.audiovisualContent])
    var file: IntentFile

    @Parameter(title: "Wait Until Done", description: "Off returns right away, while the file waits in the Queue.", default: true)
    var waitUntilDone: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Transcribe \(\.$file)") {
            \.$waitUntilDone
        }
    }

    @Dependency private var library: LibraryModel
    @Dependency private var model: ModelState

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<TranscriptEntity?> {
        guard let url = file.fileURL else { throw ShortcutsError.fileHasNoLocation }
        if model.isUnavailable { throw ModelUnavailable() }
        guard let item = library.transcribe([url]).first else { throw ShortcutsError.noLibrary }
        guard waitUntilDone else { return .result(value: nil) }
        return .result(value: TranscriptEntity(try await library.queue.result(of: item)))
    }
}

struct StartLiveSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Live Session"
    static let description = IntentDescription(
        "Starts transcribing a meeting from one app's sound and your microphone. Without a Source App, Escriba captures the one app playing sound.",
        categoryName: "Live Session"
    )

    @Parameter(title: "Source App")
    var sourceApp: SourceAppEntity?

    @Dependency private var liveSession: LiveSessionFeature
    @Dependency private var model: ModelState
    @Dependency private var language: LanguageFeature

    @MainActor func perform() async throws -> some IntentResult {
        if model.isUnavailable { throw ModelUnavailable() }
        let running = SourceAppCatalog.running()
        let app: SourceApp
        if let sourceApp {
            guard let match = SourceAppCatalog.app(sourceApp.id, in: running) else {
                throw ShortcutsError.sourceAppNotRunning(sourceApp.name)
            }
            app = match
        } else if let playing = SourceAppCatalog.onlyPlaying(in: running) {
            app = playing
        } else {
            throw $sourceApp.needsValueError("Which app's sound should the Live Session capture?")
        }
        try liveSession.start(app, language: language.active.language)
        return .result()
    }
}

struct StopLiveSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Live Session"
    static let description = IntentDescription(
        "Stops the running Live Session. Escriba then Finalizes its Transcript.",
        categoryName: "Live Session"
    )

    @Dependency private var liveSession: LiveSessionFeature

    @MainActor func perform() async throws -> some IntentResult {
        switch liveSession.state {
        case .recording, .paused: liveSession.stop()
        case .idle, .stopping, .finalizing: throw ShortcutsError.noLiveSession
        }
        return .result()
    }
}

struct GetLatestTranscriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Latest Transcript"
    static let description = IntentDescription("Returns the newest Finalized Transcript in the Library, with its title and text.")

    @Dependency private var library: LibraryModel

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<TranscriptEntity> {
        guard let latest = TranscriptPicker(library.transcripts).latest else { throw ShortcutsError.emptyLibrary }
        return .result(value: TranscriptEntity(latest))
    }
}

struct ExportTranscriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Export Transcript"
    static let description = IntentDescription("Exports a Transcript as a Markdown, plain text, subtitle or JSON file.")

    @Parameter(title: "Transcript")
    var transcript: TranscriptEntity

    @Parameter(title: "Format", default: .markdown)
    var formatOption: ExportFormatOption

    static var parameterSummary: some ParameterSummary {
        Summary("Export \(\.$transcript) as \(\.$formatOption)")
    }

    @Dependency private var library: LibraryModel

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let format = formatOption.format
        guard let current = TranscriptPicker(library.transcripts).transcripts(for: [transcript.id]).first else {
            throw ShortcutsError.transcriptDeleted(transcript.title)
        }
        let file = IntentFile(
            data: Data(Exporter.export(current, format: format).utf8),
            filename: Exporter.fileName(for: current, format: format),
            type: UTType(filenameExtension: format.fileExtension)
        )
        return .result(value: file)
    }
}

struct EscribaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TranscribeFileIntent(),
            phrases: ["Transcribe a file with \(.applicationName)"],
            shortTitle: "Transcribe File",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: StartLiveSessionIntent(),
            phrases: ["Start a Live Session in \(.applicationName)", "Start transcribing a meeting with \(.applicationName)"],
            shortTitle: "Start Live Session",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: StopLiveSessionIntent(),
            phrases: ["Stop the Live Session in \(.applicationName)", "Stop transcribing the meeting with \(.applicationName)"],
            shortTitle: "Stop Live Session",
            systemImageName: "stop.circle"
        )
        AppShortcut(
            intent: GetLatestTranscriptIntent(),
            phrases: ["Get my latest transcript from \(.applicationName)", "Get the latest \(.applicationName) transcript"],
            shortTitle: "Latest Transcript",
            systemImageName: "doc.text"
        )
        AppShortcut(
            intent: ExportTranscriptIntent(),
            phrases: ["Export a transcript from \(.applicationName)"],
            shortTitle: "Export Transcript",
            systemImageName: "square.and.arrow.up"
        )
    }
}

enum ShortcutsError: LocalizedError {
    case fileHasNoLocation
    case noLibrary
    case emptyLibrary
    case transcriptDeleted(String)
    case sourceAppNotRunning(String)
    case noLiveSession

    var errorDescription: String? {
        switch self {
        case .fileHasNoLocation: "Escriba transcribes files where they are on this Mac, and this file has no location. Save it to a folder first."
        case .noLibrary: "Escriba can't open its Library, so it has nowhere to keep the Transcript."
        case .emptyLibrary: "The Library has no Finalized Transcripts yet."
        case .transcriptDeleted(let title): "\(title) is no longer in the Library."
        case .sourceAppNotRunning(let name): "\(name) isn't running, so a Live Session can't capture it."
        case .noLiveSession: "No Live Session is recording."
        }
    }
}
