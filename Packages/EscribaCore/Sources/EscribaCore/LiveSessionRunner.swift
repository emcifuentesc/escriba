import Foundation
import Observation
import os

/// What a `LiveSessionRunner` needs from the app: the silence and microphone warnings, the Draft Transcript, Finalize,
/// and somewhere to report failures.
@MainActor
public protocol LiveSessionHost: AnyObject {
    func showSilenceWarning(until: Date)
    func hideSilenceWarning()
    /// The microphone sends no audio while the session records; the Source App still does.
    func showMicrophoneWarning()
    func hideMicrophoneWarning()
    /// Keeps the Draft Transcript in the Library as it grows: once when the session starts, then after each Utterance.
    /// `latency` is how long after its speech ended the newest Utterance arrived; nil for the first save and for
    /// Utterances a pause or Stop ended.
    func keepDraft(_ draft: Transcript, latency: Duration?)
    /// Keeps `recorded` in the Library, then Finalizes its tracks in `folder`.
    func finalize(_ recorded: Transcript, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws
    func failed(_ error: any Error)
}

/// Feeds events to a `LiveSession` state machine and carries out the effects it asks for: the recording, a tick
/// with both tracks' levels while it records, the silence warning, and Finalize, including Finalize of an interrupted
/// session.
@MainActor @Observable
public final class LiveSessionRunner {
    public private(set) var session = LiveSession()
    /// The session being recorded or Finalized; nil when idle or recovering.
    public private(set) var recording: LiveSessionRecording?
    /// The Draft Transcript of the interrupted session being Finalized; nil unless recovering.
    public private(set) var recovering: Transcript?

    @ObservationIgnored private weak var host: (any LiveSessionHost)?
    @ObservationIgnored private let tickInterval: Duration
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private var starting: (id: UUID, sourceApp: SourceApp, language: Language, speakerCount: Int?, folder: URL, drafting: Drafting?)?
    @ObservationIgnored private var startError: (any Error)?
    /// What the next `.finalize` Finalizes: a stopped recording, or an interrupted session being recovered.
    @ObservationIgnored private var recorded: (transcript: Transcript, folder: URL)?
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var microphoneStalled = false
    @ObservationIgnored private let activity: InteractiveActivity?

    private static let log = Logger(subsystem: "com.emcifuentesc.Escriba", category: "live-session")

    public init(
        host: any LiveSessionHost,
        tickInterval: Duration = .seconds(1),
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        activity: InteractiveActivity? = nil
    ) {
        self.host = host
        self.tickInterval = tickInterval
        self.now = now
        self.activity = activity
    }

    /// Starts recording `sourceApp` and the microphone into `folder`, with a Draft Transcript when given `drafting`.
    /// `speakerCount` is how many people besides Me, if the user knows.
    /// Does nothing unless idle; on failure `folder` is removed and the session stays idle.
    public func start(
        id: UUID = UUID(),
        sourceApp: SourceApp,
        language: Language,
        speakerCount: Int? = nil,
        folder: URL,
        silenceTimeout: Duration = LiveSession.defaultSilenceTimeout,
        silenceGrace: Duration = LiveSession.defaultSilenceGrace,
        drafting: Drafting? = nil
    ) throws {
        guard session.state == .idle else { return }
        session = LiveSession(silenceTimeout: silenceTimeout, silenceGrace: silenceGrace)
        starting = (id, sourceApp, language, speakerCount, folder, drafting)
        send(.start)
        if let startError {
            self.startError = nil
            throw startError
        }
    }

    /// Finalizes an interrupted Live Session from the tracks in `folder`, with `draft` as its Draft Transcript.
    /// Does nothing unless idle. A recovery cut short leaves the tracks and draft as they were, so it can be run again.
    public func recover(_ draft: Transcript, folder: URL) {
        guard session.state == .idle else { return }
        session = LiveSession()
        recorded = (draft, folder)
        recovering = draft
        Self.log.info("Recovering an interrupted Live Session")
        send(.recover)
    }

    public func pause() { send(.pause) }
    public func resume() { send(.resume) }
    public func stop() { send(.stop) }
    public func keepRecording() { send(.keepRecording) }

    private func send(_ event: LiveSessionEvent) {
        var events = [event]
        while !events.isEmpty {
            for effect in session.handle(events.removeFirst(), at: now()) {
                if let next = perform(effect) { events.append(next) }
            }
        }
        if session.state == .idle {
            recording = nil
            recovering = nil
        }
        // Only while capturing: a paused session leaves the speech model to the Queue.
        if case .recording = session.state { activity?.claim(.liveSession) } else { activity?.release(.liveSession) }
        tickWhileRecording()
    }

    /// Carries out `effect`, returning the event its immediate outcome calls for.
    private func perform(_ effect: LiveSessionEffect) -> LiveSessionEvent? {
        switch effect {
        case .beginCapture:
            guard let starting else { return .startFailed }
            self.starting = nil
            do {
                let recording = try LiveSessionRecording(
                    id: starting.id,
                    sourceApp: starting.sourceApp,
                    language: starting.language,
                    speakerCount: starting.speakerCount,
                    folder: starting.folder,
                    drafting: starting.drafting
                ) { [weak self] draft, utterance, latency in
                    self?.draftGrew(draft, by: utterance, latency: latency)
                }
                self.recording = recording
                Self.log.info("Live Session started on \(starting.sourceApp.name, privacy: .public)")
                host?.keepDraft(recording.draft, latency: nil)
                return nil
            } catch {
                try? FileManager.default.removeItem(at: starting.folder)
                Self.log.error("Live Session failed to start: \(error, privacy: .public)")
                startError = error
                return .startFailed
            }
        case .pauseCapture:
            recording?.pause()
            return nil
        case .resumeCapture:
            do {
                try recording?.resume()
                return nil
            } catch {
                Self.log.error("Live Session failed to resume: \(error, privacy: .public)")
                host?.failed(error)
                return .resumeFailed
            }
        case .finishCapture:
            finishCapture()
            return nil
        case .showSilenceWarning(let until):
            host?.showSilenceWarning(until: .now + (until - now()).timeInterval)
            return nil
        case .hideSilenceWarning:
            host?.hideSilenceWarning()
            return nil
        case .finalize:
            finalize()
            return nil
        }
    }

    private func draftGrew(_ draft: Transcript, by utterance: Utterance, latency: Duration?) {
        let role = draft.speaker(utterance.speaker)?.role.rawValue ?? "?"
        if let latency {
            Self.log.info("Draft Utterance on \(role, privacy: .public) after \(latency.timeInterval * 1000, format: .fixed(precision: 0)) ms")
        } else {
            Self.log.info("Draft Utterance on \(role, privacy: .public), ended by a pause or Stop")
        }
        host?.keepDraft(draft, latency: latency)
    }

    private func finishCapture() {
        guard let recording else { return }
        Task {
            do {
                recorded = (try await recording.stop(), recording.folder)
                send(.tracksFinished)
            } catch {
                Self.log.error("Live Session failed to stop: \(error, privacy: .public)")
                host?.failed(error)
                send(.failed)
            }
        }
    }

    private func finalize() {
        guard let recorded else { return }
        self.recorded = nil
        Task {
            do {
                try await host?.finalize(recorded.transcript, folder: recorded.folder) { fraction in
                    Task { @MainActor in self.send(.finalizeProgress(fraction)) }
                }
                send(.finalizeFinished)
            } catch {
                Self.log.error("Live Session failed to Finalize: \(error, privacy: .public)")
                host?.failed(error)
                send(.failed)
            }
        }
    }

    private func tickWhileRecording() {
        guard case .recording = session.state else {
            ticking?.cancel()
            ticking = nil
            noteMicrophone(stalled: false)
            return
        }
        guard ticking == nil else { return }
        ticking = Task { [tickInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: tickInterval)
                guard !Task.isCancelled, let recording else { return }
                noteMicrophone(stalled: recording.microphoneIsStalled)
                send(.tick(recording.levels()))
            }
        }
    }

    /// Warns while the microphone sends nothing, and restarts it once each time it stalls.
    private func noteMicrophone(stalled: Bool) {
        guard stalled != microphoneStalled else { return }
        microphoneStalled = stalled
        if stalled {
            Self.log.error("The microphone sent no audio for \(MicrophoneStream.stallAfter, privacy: .public)")
            recording?.restartMicrophone()
            host?.showMicrophoneWarning()
        } else {
            host?.hideMicrophoneWarning()
        }
    }
}

public struct LiveSessionSettings {
    static let silenceTimeoutKey = "liveSession.silenceTimeoutMinutes"
    public static let silenceTimeoutChoices = [1, 2, 5, 10, 15, 30, 60]

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Minutes of silence on both tracks before a Live Session warns that it will stop.
    public var silenceTimeoutMinutes: Int {
        get { (defaults.object(forKey: Self.silenceTimeoutKey) as? Int) ?? Int(LiveSession.defaultSilenceTimeout.components.seconds / 60) }
        nonmutating set { defaults.set(newValue, forKey: Self.silenceTimeoutKey) }
    }
}

public extension Duration {
    var timeInterval: TimeInterval {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
