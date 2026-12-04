import ChiefCore
import Foundation
import Observation

struct VoiceFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The peer only completes device requests when the test releases them. State,
/// click coalescing, cancellation and generation ownership live in GlobalVoiceSession.
@MainActor @Observable final class VoiceMedia {
    enum Event: Sendable { case levels(Double, Double), speaking(Bool), failed }
    static var calls: [VoiceMedia] = []
    let generation: Int
    let onEvent: @MainActor @Sendable (VoiceMedia, Event) -> Void
    let isRemoteSpeaking = false
    var failure: String?
    var phase = "new"
    var target: Bool?
    var requests: [Bool] = []
    var holdClose = false
    @ObservationIgnored var pending: CheckedContinuation<Void, Never>?
    @ObservationIgnored var drain: [CheckedContinuation<Void, Never>] = []

    init(onEvent: @escaping @MainActor @Sendable (VoiceMedia, Event) -> Void) {
        self.onEvent = onEvent
        generation = Self.calls.count + 1
        Self.calls.append(self)
    }

    func offer() async throws -> String {
        try await hold("offer")
        return "offer-\(generation)"
    }

    func connect(answer: String) async throws {
        guard answer == "answer-offer-\(generation)" else { throw VoiceFailure("answer belongs to another offer") }
        try await hold("answer")
    }

    func setMicrophoneMuted(_ muted: Bool) async throws {
        target = muted
        requests.append(muted)
        defer { target = nil }
        try await hold("microphone")
    }

    func hold(_ name: String) async throws {
        guard phase != "closing", phase != "closed", pending == nil else {
            throw VoiceFailure("overlapping device operation \(name) in \(phase)")
        }
        phase = name
        await withCheckedContinuation { pending = $0 }
        if phase == "closing" || phase == "closed" { throw CancellationError() }
    }

    func release() {
        let waiter = pending
        pending = nil
        phase = "ready"
        waiter?.resume()
    }

    func fail(_ message: String) {
        failure = message
        onEvent(self, .failed)
    }

    func close() async {
        guard phase != "closed" else { return }
        phase = "closing"
        let waiter = pending
        pending = nil
        waiter?.resume()
        if !holdClose { phase = "closed"; return }
        await withCheckedContinuation { drain.append($0) }
    }

    func finishClose() {
        phase = "closed"
        let waiters = drain
        drain.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}

private struct Endpoint: RuntimeConnectionSource {
    let connection: RuntimeConnection
    func start() async throws -> RuntimeConnection { connection }
    func status() async throws -> RuntimeConnection? { connection }
    func stop(expectedEpoch: String?) async throws {}
    func setOutputLocale(_ locale: String) throws {}
}

@main @MainActor private enum Driver {
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let data = try Data(contentsOf: root.appendingPathComponent("runtime/connection.json"))
        struct Discovery: Decodable { let port, protocolVersion, pid: Int; let epoch, token, dataDir: String }
        let d = try JSONDecoder().decode(Discovery.self, from: data)
        let endpoint = Endpoint(connection: RuntimeConnection(port: d.port, token: d.token, epoch: d.epoch,
            protocolVersion: d.protocolVersion, pid: d.pid, dataDir: d.dataDir))
        let client = RuntimeClient(storageDirectory: root, connectionSource: endpoint)
        try await client.start()
        let session = GlobalVoiceSession(client: client)
        func current() throws -> VoiceMedia {
            guard let value = VoiceMedia.calls.last else { throw VoiceFailure("no device was requested") }
            return value
        }
        // Register before observing, so a transition between a command and a
        // wait is also witnessed. The controller bounds each request externally.
        func until(_ predicate: () -> Bool) async throws {
            while true {
                let change = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let ready = withObservationTracking {
                    if case .failed = session.state { return true }
                    return predicate()
                } onChange: { change.continuation.yield(()) }
                if case let .failed(reason) = session.state { throw VoiceFailure(reason) }
                if ready { change.continuation.finish(); return }
                var events = change.stream.makeAsyncIterator()
                _ = await events.next()
                change.continuation.finish()
            }
        }

        func publish() throws {
            let latest = VoiceMedia.calls.last
            let value: [String: Any] = ["state": String(describing: session.state), "muted": session.isMicrophoneMuted,
                "speaking": session.isRemoteSpeaking, "input": session.microphoneLevel, "output": session.playbackLevel,
                "generation": VoiceMedia.calls.count, "requests": latest?.requests ?? []]
            let line = try JSONSerialization.data(withJSONObject: value)
            FileHandle.standardOutput.write(line + [10])
        }
        try publish()
        while let command = await Task.detached(operation: { readLine() }).value {
            switch command {
            case "start": session.start()
            case "stop":
                VoiceMedia.calls.last?.holdClose = true
                session.stop()
            case "toggle": session.toggleMicrophone()
            case "mute", "unmute": session.setMicrophoneMuted(command == "mute")
            case "wait-offer", "wait-answer", "wait-microphone", "wait-closing":
                let phase = String(command.dropFirst(5))
                try await until { VoiceMedia.calls.last?.phase == phase }
            case "wait-listening": try await until { session.state == .listening }
            case "wait-idle": try await until { session.state == .idle }
            case "wait-muted", "wait-unmuted":
                try await until { session.isMicrophoneMuted == (command == "wait-muted") }
            case "release": try current().release()
            case "release-close": try current().finishClose()
            case "levels", "late-levels":
                let media = command == "late-levels" ? VoiceMedia.calls.dropLast().last : VoiceMedia.calls.last
                guard let media else { throw VoiceFailure("missing media generation") }
                media.onEvent(media, .levels(0.75, 0.5))
                media.onEvent(media, .speaking(true))
            case "quit":
                guard session.state == .idle else { throw VoiceFailure("live session at exit") }
                await client.close()
                return
            default: throw VoiceFailure("unknown fixture command \(command)")
            }
            try publish()
        }
    }
}
