import AVFoundation
import ChiefCore
import ChiefVoice
import Foundation

private struct LocalRuntime: RuntimeConnectionSource {
    let connection: RuntimeConnection
    func start() async throws -> RuntimeConnection { connection }
    func status() async throws -> RuntimeConnection? { connection }
    func stop(expectedEpoch: String?) async throws {}
    func setOutputLocale(_ locale: String) throws {}
}

private struct Failure: Error, CustomStringConvertible { let description: String }

@main @MainActor private enum RestartReplay {
    static func main() async throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            print("Existing microphone authorization is required.")
            exit(2)
        }
        let args = CommandLine.arguments, profile = URL(fileURLWithPath: args[3])
        let source = LocalRuntime(connection: RuntimeConnection(port: Int(args[1])!, token: args[2], epoch: "replay",
            protocolVersion: RuntimeProtocol.version, pid: Int(getpid()), dataDir: profile.path))
        let client = RuntimeClient(storageDirectory: profile, connectionSource: source)
        try await client.start()
        let session = GlobalVoiceSession(client: client)
        func wait(_ description: String, for expected: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(20)
            while !expected() {
                if case let .failed(reason) = session.state { throw Failure(description: reason) }
                guard ContinuousClock.now < deadline else { throw Failure(description: description) }
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        session.start()
        try await wait("first call") { session.state == .listening }
        session.toggleMicrophone()
        try await wait("confirmed mute") { session.isMicrophoneMuted }
        session.toggleMicrophone()
        try await wait("confirmed unmute") { !session.isMicrophoneMuted }
        session.toggleMicrophone()
        try await Task.sleep(for: .milliseconds(30))
        session.toggleMicrophone()
        try await wait("in-flight mute applied") { session.isMicrophoneMuted }
        try await wait("second click restored input") { !session.isMicrophoneMuted }

        session.toggleMicrophone()
        try await Task.sleep(for: .milliseconds(30))
        session.stop()
        guard session.state == .stopping else { throw Failure(description: "missing device drain") }
        session.start()
        session.start()
        try await wait("one fresh call after drain") { session.state == .listening }
        try await Task.sleep(for: .milliseconds(700))
        guard session.state == .listening, !session.isMicrophoneMuted, !session.isRemoteSpeaking else {
            throw Failure(description: "retired call changed its replacement")
        }
        session.stop()
        session.start()
        session.stop()
        try await wait("cancelled restart") { session.state == .idle }
        await client.close()
    }
}
