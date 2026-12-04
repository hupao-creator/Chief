import ChiefCore
import Foundation
import Observation

/// Retain one session for the workspace. Only an explicit start requests audio
/// access. Navigation and changes to the selected reading Thread have no effect.
@MainActor @Observable
public final class GlobalVoiceSession {
    public enum State: Equatable, Sendable {
        case idle, connecting, listening, stopping
        case failed(String)
    }
    public private(set) var state: State = .idle
    public private(set) var isMicrophoneMuted = false
    public private(set) var isRemoteSpeaking = false
    public private(set) var microphoneLevel = 0.0
    public private(set) var playbackLevel = 0.0
    private let client: RuntimeClient
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var microphoneTransition: Task<Void, Never>?
    @ObservationIgnored private var requestedMute = false
    @ObservationIgnored private var restartAfterStop = false
    @ObservationIgnored private var media: VoiceMedia?
    @ObservationIgnored private var diagnosticTrace: DevDiagnostics.Trace?

    public init(client: RuntimeClient) { self.client = client }

    public func start() {
        if state == .stopping { restartAfterStop = true; return }
        guard operation == nil else { return }
        requestedMute = false
        let media = VoiceMedia { [weak self] source, event in
            guard let self, self.media === source else { return }
            switch event {
            case let .levels(input, output) where self.state == .listening:
                self.microphoneLevel = self.isMicrophoneMuted ? 0 : input
                self.playbackLevel = output
            case let .speaking(speaking) where self.state == .listening:
                self.isRemoteSpeaking = speaking
            case .failed where self.state != .stopping:
                DevDiagnostics.event("voice.media", "device_or_connection_failed", trace: self.diagnosticTrace)
                self.stop()
            default: break
            }
        }
        self.media = media
        let trace = DevDiagnostics.makeTrace()
        diagnosticTrace = trace
        DevDiagnostics.event("voice.session", "connecting", trace: trace)
        state = .connecting
        operation = Task { [weak self, client] in
            var failure: String?
            do {
                guard await client.connectionStatus() == .connected else {
                    throw VoiceFailure("Connect to the Chief runtime before starting Voice Mode.")
                }
                let offer: String
                do { offer = try await media.offer() }
                catch {
                    if !Task.isCancelled { DevDiagnostics.event("voice.media", "offer_failed", trace: trace) }
                    throw error
                }
                try await DevDiagnostics.$trace.withValue(trace) {
                    try await client.runGlobalVoice(offer: offer) { [weak self] answer in
                        do { try await media.connect(answer: answer) }
                        catch {
                            if !Task.isCancelled { DevDiagnostics.event("voice.media", "negotiation_failed", trace: trace) }
                            throw error
                        }
                        let speaking = await media.isRemoteSpeaking
                        await self?.listening(media, speaking: speaking)
                    }
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
            await media.close()
            let reason = await media.failure ?? failure
            guard let self, self.media === media else { return }
            self.media = nil
            self.operation = nil
            self.microphoneTransition?.cancel()
            self.microphoneTransition = nil
            self.isMicrophoneMuted = false
            self.microphoneLevel = 0
            self.playbackLevel = 0
            self.isRemoteSpeaking = false
            self.state = reason.map(State.failed) ?? .idle
            if case .failed = self.state { DevDiagnostics.event("voice.session", "failed", trace: trace) }
            else { DevDiagnostics.event("voice.session", "ended", trace: trace) }
            self.diagnosticTrace = nil
            if self.restartAfterStop {
                self.restartAfterStop = false
                self.start()
            }
        }
    }

    private func listening(_ media: VoiceMedia, speaking: Bool) {
        guard self.media === media, state == .connecting else { return }
        isRemoteSpeaking = speaking
        state = .listening
        DevDiagnostics.event("voice.session", "media_ready", trace: diagnosticTrace)
    }

    public func toggleMicrophone() { setMicrophoneMuted(!requestedMute) }

    /// Publish the confirmed device state. Clicks during a transition update
    /// its destination without racing another hardware reconfiguration.
    public func setMicrophoneMuted(_ muted: Bool) {
        guard state == .listening, let media else { return }
        requestedMute = muted
        guard microphoneTransition == nil, isMicrophoneMuted != muted else { return }
        microphoneTransition = Task {
            defer { if self.media === media { microphoneTransition = nil } }
            while self.media === media, state == .listening, requestedMute != isMicrophoneMuted {
                let target = requestedMute
                do { try await media.setMicrophoneMuted(target) }
                catch {
                    guard self.media === media, state == .listening, !Task.isCancelled else { return }
                    DevDiagnostics.failure("voice.device_transition", error, trace: diagnosticTrace)
                    await media.fail(error.localizedDescription)
                    return
                }
                guard self.media === media, state == .listening else { return }
                isMicrophoneMuted = target
                if target { microphoneLevel = 0 }
                DevDiagnostics.event("voice.session", target ? "microphone_muted" : "microphone_unmuted", trace: diagnosticTrace)
            }
        }
    }

    /// Release the device and transport before admitting another call.
    public func stop() {
        restartAfterStop = false
        guard let operation, state != .stopping else { return }
        state = .stopping
        DevDiagnostics.event("voice.session", "stopping", trace: diagnosticTrace)
        isMicrophoneMuted = false
        microphoneLevel = 0
        playbackLevel = 0
        isRemoteSpeaking = false
        microphoneTransition?.cancel()
        operation.cancel()
        if let media { Task { await media.close() } }
    }

    isolated deinit {
        microphoneTransition?.cancel()
        operation?.cancel()
        if let media { Task { await media.close() } }
    }
}
