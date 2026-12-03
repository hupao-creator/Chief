import Darwin
import Foundation
import ChiefCore
import Synchronization

/// System termination can bypass the SwiftUI Quit command. Launch a small,
/// headless copy to finish cooperative shutdown after this process has exited.
/// Explicit Quit disarms it after the workspace has stopped successfully.
final class NativeRuntimeExitCleanup: Sendable {
    let diagnosticTrace = DevDiagnostics.makeTrace()
    private let completed = Mutex(false)
    private let helperStarted = Mutex(false)
    private let helperFinished = DispatchGroup()
    private let quittingEpoch = Mutex<String?>(nil)
    private let profile: RuntimeProfile
    private let executable: URL

    init(profile: RuntimeProfile, executable: URL) {
        self.profile = profile; self.executable = executable
        atexit_b { [self] in
            prepareForExit()
            // Ordinary exit retains helper-launch admission. The independent
            // exit watchdog can still force _exit if this launch is stuck.
            helperFinished.wait()
        }
    }
    func prepareForExit() {
        guard !completed.withLock({ $0 }) else { return }
        let first = helperStarted.withLock { started in
            guard !started else { return false }
            started = true; helperFinished.enter(); return true
        }
        guard first else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { helperFinished.leave() }
            let epoch = quittingEpoch.withLock { $0 } ?? currentEpoch()
            let process = Process()
            process.executableURL = executable
            process.arguments = ["--finish-runtime", profile.dataDirectory.path, epoch]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() }
            catch { DevDiagnostics.event("workspace.quit", "helper_launch_failed", trace: diagnosticTrace) }
        }
    }
    // Capture before asynchronous cleanup: discovery may already belong to a
    // reopened application by the time this process reaches atexit.
    func captureEpoch() {
        let epoch = currentEpoch()
        quittingEpoch.withLock { $0 = epoch }
    }
    private func currentEpoch() -> String {
        do { return try profile.readConnection()?.epoch ?? "" }
        catch {
            DevDiagnostics.event("workspace.quit", "discovery_failed", trace: diagnosticTrace)
            return ""
        }
    }
    func disarm() { completed.withLock { $0 = true } }

    static func finish(directory: URL, epoch: String) async {
        let trace = DevDiagnostics.makeTrace()
        let lease: RuntimeProfileClientLease
        do { lease = try await acquireCleanupLease(directory) }
        catch {
            // A busy profile can be retried until the lease deadline. Only its
            // final refusal reaches here; no Runtime stop has been attempted.
            let phase: StaticString = (error as? RuntimeError)?.code == "PROFILE_MAINTENANCE" ? "lease_timed_out" : "lease_failed"
            DevDiagnostics.event("workspace.exit_helper", phase, trace: trace)
            return
        }
        defer { withExtendedLifetime(lease) {} }
        do {
            let profile = lease.profile
            // Never stop a replacement owner started after the old application exited.
            try await RuntimeProcessManager(profile: profile).stop(expectedEpoch: epoch)
        } catch {
            let phase: StaticString = (error as? RuntimeError)?.code == "STOP_TIMEOUT" ? "stop_timed_out" : "stop_failed"
            DevDiagnostics.event("workspace.exit_helper", phase, trace: trace)
        }
    }

    private static func acquireCleanupLease(_ directory: URL) async throws -> RuntimeProfileClientLease {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while true {
            try Task.checkCancellation()
            do { return try RuntimeProfileClientLease(dataDirectory: directory) }
            catch let error as RuntimeError where error.code == "PROFILE_MAINTENANCE" && ContinuousClock.now < deadline {
                // Another profile's short admission or fresh operation must not
                // make the exit helper abandon its owned runtime immediately.
                // Failed acquisition has released every descriptor before wait.
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}
