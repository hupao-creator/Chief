import CryptoKit
import Darwin
import Foundation
import Observation
import ChiefCore
import ChiefPluginAPI

/// Bookmark receipts are immutable per content version. Foreground visits use
/// a separate history so marking a bookmark as read cannot create a visit.
@MainActor @Observable
final class NativeThreadReadHistory {
    @Observable fileprivate final class Entry {
        let thread: ApplicationThreadRef
        let version: JSONText
        let name: String
        let url: URL
        var read: Bool
        init(thread: ApplicationThreadRef, version: JSONText, name: String, directory: URL) {
            self.thread = thread
            self.version = version
            self.name = name
            url = directory.appendingPathComponent(name)
            read = FileManager.default.fileExists(atPath: url.path)
        }
    }

    private struct Visit: Codable, Sendable {
        let id: [UInt16]
        let readAt: Double
    }

    nonisolated private static let recentLimit = 512
    // The profile reset allowlist owns hashed files in this directory. The
    // domains have no NUL separators, unlike the bookmark receipt preimage.
    nonisolated private static let recentName = fileKey("overview-recent-agent-reads")
    private static let recentLockName = fileKey("overview-recent-agent-reads-lock")
    private let directory: URL
    @ObservationIgnored private var entries: [ApplicationThreadRef: [JSONText: Entry]] = [:]
    @ObservationIgnored private var entriesByName: [String: [Entry]] = [:]
    private(set) var recentAgentReads: [JSONText: Double] = [:]
    /// Changes whenever an existing result can become read, so environment
    /// snapshots keyed by this history invalidate exactly on unread changes.
    private(set) var revision = 0

    init(profile: URL) {
        directory = profile.appendingPathComponent("thread-reading", isDirectory: true)
        refreshRecentAgentReads()
    }

    nonisolated var directoryURL: URL { directory }
    nonisolated var recentReadsURL: URL { directory.appendingPathComponent(Self.recentName) }

    func refreshRecentAgentReads() {
        if let next = try? readRecentAgentReads() { installRecentAgentReads(next) }
    }

    /// A background reader installs its snapshot only on the main actor.
    func installRecentAgentReads(_ next: [JSONText: Double]) {
        if next != recentAgentReads { recentAgentReads = next }
    }

    nonisolated static func readReceiptNames(at directory: URL) throws -> Set<String> {
        do { return try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
    }

    func recordRecentAgentRead(_ id: JSONText) throws {
        let readAt = Date.now.timeIntervalSince1970
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let lockURL = directory.appendingPathComponent(Self.recentLockName)
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var file = stat()
        guard fstat(fd, &file) == 0, (file.st_mode & S_IFMT) == S_IFREG, file.st_uid == getuid() else {
            throw CocoaError(.fileWriteNoPermission)
        }
        // Native clients can share a profile. Merge under a stable lock so
        // another client's read or preference write cannot overwrite a visit.
        let acquire: (Int32, Int32) -> Int32 = flock
        while acquire(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        var next = try readRecentAgentReads()
        next[id] = max(next[id] ?? 0, readAt)
        if next.count > Self.recentLimit, let oldest = next.min(by: { $0.value < $1.value }) {
            next.removeValue(forKey: oldest.key)
        }
        let visits = next.map { Visit(id: $0.key.codeUnits, readAt: $0.value) }
        try JSONEncoder().encode(visits).write(to: recentURL, options: .atomic)
        recentAgentReads = next
    }

    private var recentURL: URL { recentReadsURL }

    private func readRecentAgentReads() throws -> [JSONText: Double] {
        try Self.readRecentAgentReads(at: recentURL)
    }

    nonisolated static func readRecentAgentReads(at url: URL) throws -> [JSONText: Double] {
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let data = try Data(contentsOf: url)
            let visits = try JSONDecoder().decode([Visit].self, from: data)
            let newest = visits.filter { !$0.id.isEmpty && $0.readAt.isFinite && $0.readAt >= 0 }
                .sorted { $0.readAt > $1.readAt }.prefix(Self.recentLimit)
            // Preserve UTF-16 wire identity rather than normalizing String keys.
            return Dictionary(newest.map { (JSONText(codeUnits: $0.id), $0.readAt) }, uniquingKeysWith: max)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return [:]
        }
    }

    func isUnread(_ thread: ApplicationThreadRef, version: JSONText) -> Bool {
        !entry(thread, version: version).read
    }

    /// The catalog owns the current version. An outgoing card or a late reader
    /// can still look up its own receipt without replacing the current observer.
    func unreadVersion(_ thread: ApplicationThreadRef, version: JSONText?) -> JSONText? {
        guard let version else {
            if let removed = entries.removeValue(forKey: thread) {
                for entry in removed.values { forgetName(entry) }
            }
            return nil
        }
        let current = entry(thread, version: version)
        if let versions = entries[thread], versions.count > 1 {
            for (other, entry) in versions where other != version { forgetName(entry) }
            entries[thread] = [version: current]
        }
        return current.read ? nil : version
    }

    private func forgetName(_ entry: Entry) {
        entriesByName[entry.name]?.removeAll { $0 === entry }
        if entriesByName[entry.name]?.isEmpty == true { entriesByName.removeValue(forKey: entry.name) }
    }

    /// Immutable positives are final. The shared directory listing covers all outstanding versions.
    func confirmedReads(in unread: [ApplicationThreadRef: JSONText], matching receipts: Set<String>) -> [ApplicationThreadRef] {
        guard !unread.isEmpty, !receipts.isEmpty else { return [] }
        // Supplied names are checked against the catalog's already registered
        // versions. A few peer acknowledgments need only a few index lookups.
        if receipts.count < unread.count {
            var confirmed: [ApplicationThreadRef] = []
            var changed = false
            for name in receipts {
                for entry in entriesByName[name] ?? [] where unread[entry.thread] == entry.version {
                    if !entry.read { entry.read = true; changed = true }
                    confirmed.append(entry.thread)
                }
            }
            if changed { revision &+= 1 }
            return confirmed
        }
        var changed = false
        let confirmed = unread.compactMap { thread, version -> ApplicationThreadRef? in
            let current = entry(thread, version: version)
            guard current.read || receipts.contains(current.name) else { return nil }
            if !current.read { current.read = true; changed = true }
            return thread
        }
        if changed { revision &+= 1 }
        return confirmed
    }

    func markRead(_ thread: ApplicationThreadRef, version: JSONText) throws {
        let entry = entry(thread, version: version)
        guard !entry.read else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        do { try Data().write(to: entry.url, options: .withoutOverwriting) }
        catch let error as CocoaError where error.code == .fileWriteFileExists { }
        entry.read = true
        revision &+= 1
    }

    private func entry(_ thread: ApplicationThreadRef, version: JSONText) -> Entry {
        if let cached = entries[thread]?[version] { return cached }
        // Catalog identifiers exclude control characters. Keep them out of file paths.
        let key = [thread.typeID, thread.threadID, version].map(\.string).joined(separator: "\u{0}")
        let entry = Entry(thread: thread, version: version, name: Self.fileKey(key), directory: directory)
        entries[thread, default: [:]][version] = entry
        entriesByName[entry.name, default: []].append(entry)
        return entry
    }

    nonisolated private static func fileKey(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension HarnessThread {
    var bookmarkVersion: JSONText? {
        guard isOrdinaryAgent, let execution = observation.latestExecution,
              execution.status == .completed else { return nil }
        return execution.executionID
    }
}
