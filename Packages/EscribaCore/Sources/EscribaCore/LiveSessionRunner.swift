import Foundation
import Observation
import os

/// What a `LiveSessionRunner` needs from the app: the silence warning, Finalize, and somewhere to report failures.
@MainActor
public protocol LiveSessionHost: AnyObject {
    func showSilenceWarning(until: Date)
    func hideSilenceWarning()
    /// Keeps `recorded` in the Library, then Finalizes its tracks in `folder`.
    func finalize(_ recorded: Transcript, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws
    func failed(_ error: any Error)
}

/// Feeds events to a `LiveSession` state machine and carries out the effects it asks for: the recording, a tick
/// with both tracks' levels while it records, the silence warning, and Finalize.
@MainActor @Observable
public final class LiveSessionRunner {
    public private(set) var session = LiveSession()
    /// The session being recorded or Finalized; nil when idle.
    public private(set) var recording: LiveSessionRecording?

    @ObservationIgnored private weak var host: (any LiveSessionHost)?
    @ObservationIgnored private let tickInterval: Duration
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private var starting: (id: UUID, sourceApp: SourceApp, language: Language, folder: URL)?
    @ObservationIgnored private var startError: (any Error)?
    @ObservationIgnored private var recorded: Transcript?
    @ObservationIgnored private var ticking: Task<Void, Never>?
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

    /// Starts recording `sourceApp` and the microphone into `folder`. Does nothing unless idle; on failure `folder` is
    /// removed and the session stays idle.
    public func start(
        id: UUID = UUID(),
        sourceApp: SourceApp,
        language: Language,
        folder: URL,
        silenceTimeout: Duration = LiveSession.defaultSilenceTimeout,
        silenceGrace: Duration = LiveSession.defaultSilenceGrace
    ) throws {
        guard session.state == .idle else { return }
        session = LiveSession(silenceTimeout: silenceTimeout, silenceGrace: silenceGrace)
        starting = (id, sourceApp, language, folder)
        send(.start)
        if let startError {
            self.startError = nil
            throw startError
        }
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
        if session.state == .idle { recording = nil }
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
                recording = try LiveSessionRecording(
                    id: starting.id, sourceApp: starting.sourceApp, language: starting.language, folder: starting.folder
                )
                Self.log.info("Live Session started on \(starting.sourceApp.name, privacy: .public)")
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

    private func finishCapture() {
        guard let recording else { return }
        Task {
            do {
                recorded = try await recording.stop()
                send(.tracksFinished)
            } catch {
                Self.log.error("Live Session failed to stop: \(error, privacy: .public)")
                host?.failed(error)
                send(.failed)
            }
        }
    }

    private func finalize() {
        guard let recorded, let recording else { return }
        self.recorded = nil
        Task {
            do {
                try await host?.finalize(recorded, folder: recording.folder) { fraction in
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
            return
        }
        guard ticking == nil else { return }
        ticking = Task { [tickInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: tickInterval)
                guard !Task.isCancelled, let recording else { return }
                send(.tick(recording.levels()))
            }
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
