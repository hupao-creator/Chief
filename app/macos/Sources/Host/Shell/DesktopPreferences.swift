import Darwin
import Foundation
import Observation
import ChiefCore

/// Client preferences remain available when the execution service is unavailable.
/// A successful setter means the new value was saved; failed writes leave it unchanged.
@MainActor @Observable
public final class DesktopPreferences {
    public private(set) var selectedThreadID: String?
    private(set) var overviewSelection: NativeOverviewTagSelection?
    private(set) var overviewRunningDirectories: Set<String> = []
    private(set) var overviewDirectoryTags: [String: String] = [:]
    public private(set) var applicationLastOpened: [String: Double] = [:]
    public private(set) var applicationCollectionReading: [String: ApplicationCollectionReading] = [:]
    @ObservationIgnored private(set) var collectionReadingRevision: UInt64 = 0
    public private(set) var general = NativeGeneralPreferences()
    public private(set) var onboardingCompleted = false
    public private(set) var onboardingPending = false
    public private(set) var readError: String?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var savedFile: (selection: NativeOverviewTagSelection?, info: stat)?

    @ObservationIgnored private var writeAccess: Result<Void, Error>?
    @ObservationIgnored private var queuedWrites: [@MainActor () -> Void] = []
    var hasQueuedWrites: Bool { !queuedWrites.isEmpty }

    let threadReadHistory: NativeThreadReadHistory

    private struct SavedState: Codable, Equatable, Sendable {
        // Unknown keys in earlier files, including the old UI overrides, are ignored.
        var selectedThreadId: String?
        var overviewSelection: NativeOverviewTagSelection?
        var overviewDirectoryTags: [String: String] = [:]
        var overviewRunningDirectories: Set<String> = []
        var interfaceTheme: String?
        var vimNavigationEnabled: Bool?
        var fullScreenWallpaperEnabled: Bool?

        var general: NativeGeneralPreferences {
            var preferences = NativeGeneralPreferences()
            preferences.theme = interfaceTheme.flatMap(NativeGeneralPreferences.Theme.init(rawValue:)) ?? .system
            preferences.vimNavigationEnabled = vimNavigationEnabled ?? false
            preferences.fullScreenWallpaperEnabled = fullScreenWallpaperEnabled ?? false
            return preferences
        }

        var onboardingCompleted: Bool?
        var applicationLastOpened: [String: Double] = [:]
        var applicationCollectionReading: [String: ApplicationCollectionReading] = [:]

        init() {}

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            selectedThreadId = try values.decodeIfPresent(String.self, forKey: .selectedThreadId)
            overviewSelection = try values.decodeIfPresent(NativeOverviewTagSelection.self, forKey: .overviewSelection)
            overviewDirectoryTags = try values.decodeIfPresent([String: String].self, forKey: .overviewDirectoryTags) ?? [:]
            overviewRunningDirectories = try values.decodeIfPresent(Set<String>.self, forKey: .overviewRunningDirectories) ?? []
            interfaceTheme = try values.decodeIfPresent(String.self, forKey: .interfaceTheme)
            vimNavigationEnabled = try values.decodeIfPresent(Bool.self, forKey: .vimNavigationEnabled)
            fullScreenWallpaperEnabled = try values.decodeIfPresent(Bool.self, forKey: .fullScreenWallpaperEnabled)
            onboardingCompleted = try values.decodeIfPresent(Bool.self, forKey: .onboardingCompleted)
            applicationLastOpened = try values.decodeIfPresent([String: Double].self, forKey: .applicationLastOpened) ?? [:]
            applicationCollectionReading = try values.decodeIfPresent([String: ApplicationCollectionReading].self, forKey: .applicationCollectionReading) ?? [:]
            guard applicationLastOpened.allSatisfy({ !$0.key.isEmpty && $0.key.utf16.count <= 512
                && $0.value.isFinite && $0.value >= 0 }),
                  applicationCollectionReading.allSatisfy({ !$0.key.isEmpty && $0.key.utf16.count <= 512 && $0.value.valid })
            else { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    public init(directory: URL) {
        threadReadHistory = NativeThreadReadHistory(profile: directory)
        fileURL = directory.appendingPathComponent("desktop-preferences.json")
        do {
            guard let state = try Self.readState(at: fileURL) else { return }
            general = state.general
            selectedThreadID = state.selectedThreadId
            overviewSelection = state.overviewSelection
            overviewDirectoryTags = state.overviewDirectoryTags
            overviewRunningDirectories = state.overviewRunningDirectories
            applicationLastOpened = state.applicationLastOpened
            applicationCollectionReading = state.applicationCollectionReading
            // A valid preexisting file establishes prior use unless setup was pending.
            onboardingCompleted = state.onboardingCompleted ?? true
            onboardingPending = state.onboardingCompleted == false
        } catch { readError = error.localizedDescription }
    }

    private nonisolated static func readState(at url: URL) throws -> SavedState? {
        do { return try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
    }

    nonisolated var stateURL: URL { fileURL }

    nonisolated static func readApplicationCollectionReading(at url: URL) throws -> [String: ApplicationCollectionReading] {
        try readState(at: url)?.applicationCollectionReading ?? [:]
    }

    public func recordApplicationReading(key: String, value: ApplicationCollectionReading) throws {
        try updateApplicationReading(key: key) { $0 = value }
    }

    func updateApplicationReading<Value>(key: String, _ edit: (inout ApplicationCollectionReading) -> Value) throws -> Value {
        guard !key.isEmpty, key.utf16.count <= 512 else { throw CocoaError(.validationMissingMandatoryProperty) }
        return try persist { state in
            var reading = state.applicationCollectionReading[key] ?? .init()
            let result = edit(&reading)
            guard reading.valid else { throw CocoaError(.validationMissingMandatoryProperty) }
            state.applicationCollectionReading[key] = reading
            return result
        }
    }

    func installReading(_ next: [String: ApplicationCollectionReading]) {
        guard next != applicationCollectionReading else { return }
        applicationCollectionReading = next
        collectionReadingRevision &+= 1
    }

    public func selectThread(_ value: String?) throws {
        if let value, value.isEmpty || value.utf16.count > 128 {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try persist { $0.selectedThreadId = value }
        selectedThreadID = value
    }

    func setGeneral(_ next: NativeGeneralPreferences, onError: @escaping (Error) -> Void) {
        let previous = general
        guard next != previous else { return }
        whenWritable { [self] in
            do {
                // A different client may have changed another field since this form was drawn.
                try persist { state in
                    if next.theme != previous.theme { state.interfaceTheme = next.theme.rawValue }
                    if next.vimNavigationEnabled != previous.vimNavigationEnabled { state.vimNavigationEnabled = next.vimNavigationEnabled }
                    if next.fullScreenWallpaperEnabled != previous.fullScreenWallpaperEnabled { state.fullScreenWallpaperEnabled = next.fullScreenWallpaperEnabled }
                }
            } catch { onError(error) }
        }
    }

    public func setOnboardingCompleted(_ completed: Bool) throws {
        try persist { $0.onboardingCompleted = completed }
        onboardingCompleted = completed
        onboardingPending = !completed
    }

    // A real click may reassert this window's choice after a peer chose a
    // different space. Ordinary catalog reconciliation only saves a local change.
    func hasCurrentOverviewSpace(_ selection: NativeOverviewTagSelection) -> Bool {
        guard let savedFile, savedFile.selection == selection else { return false }
        var current = stat()
        return lstat(fileURL.path, &current) == 0 && current.st_dev == savedFile.info.st_dev
            && current.st_ino == savedFile.info.st_ino && current.st_ctimespec.tv_sec == savedFile.info.st_ctimespec.tv_sec
            && current.st_ctimespec.tv_nsec == savedFile.info.st_ctimespec.tv_nsec
    }

    func selectOverviewSpace(_ selection: NativeOverviewTagSelection, explicit: Bool = true) throws {
        guard explicit || overviewSelection != selection else { return }
        try persist { state in
            state.overviewSelection = selection
            if selection.runningTag == true {
                state.overviewRunningDirectories.insert(selection.scope)
                state.overviewDirectoryTags.removeValue(forKey: selection.scope)
            } else if selection.kind == .semantic, selection.scope != NativeOverviewSelection.inboxScope {
                state.overviewRunningDirectories.remove(selection.scope)
                state.overviewDirectoryTags[selection.scope] = selection.tag
            }
        }
        overviewSelection = selection
    }

    /// Interactive callers keep event order if another client owns the profile.
    /// A suspended peer can delay durability without suspending the main actor.
    func whenWritable(_ action: @escaping @MainActor () -> Void) {
        if writeAccess != nil { action(); return }
        if hasQueuedWrites { queuedWrites.append(action); return }
        do {
            let handle = try openWriter()
            if try Self.lockWriter(handle, wait: false) {
                defer { try? handle.close() }
                runWithWriteAccess(.success(()), actions: [action])
            } else {
                queuedWrites.append(action)
                let waiter = Task.detached(priority: .userInitiated) {
                    Result<Void, Error> { _ = try Self.lockWriter(handle, wait: true) }
                }
                Task {
                    let access = await waiter.value
                    defer { try? handle.close() }
                    let actions = queuedWrites
                    queuedWrites.removeAll()
                    runWithWriteAccess(access, actions: actions)
                }
            }
        } catch { runWithWriteAccess(.failure(error), actions: [action]) }
    }

    private func runWithWriteAccess(_ access: Result<Void, Error>, actions: [@MainActor () -> Void]) {
        writeAccess = access
        defer { writeAccess = nil }
        for action in actions { action() }
    }

    private func openWriter() throws -> FileHandle {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Atomic replacement changes the preferences inode. The directory is
        // stable for the lifetime of the native client profile lease.
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private nonisolated static func lockWriter(_ handle: FileHandle, wait: Bool) throws -> Bool {
        let acquire: (Int32, Int32) -> Int32 = flock
        while acquire(handle.fileDescriptor, wait ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
            if !wait && errno == EWOULDBLOCK { return false }
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return true
    }

    private func persist<Value>(_ edit: (inout SavedState) throws -> Value) throws -> Value {
        if let writeAccess {
            try writeAccess.get()
            return try editFile(edit)
        }
        let handle = try openWriter()
        defer { try? handle.close() }
        _ = try Self.lockWriter(handle, wait: true)
        return try editFile(edit)
    }

    private func editFile<Value>(_ edit: (inout SavedState) throws -> Value) throws -> Value {
        let directory = fileURL.deletingLastPathComponent()
        let previous = try Self.readState(at: fileURL)
        var state = previous ?? SavedState()
        let result = try edit(&state)
        if state != previous { try write(state, in: directory) }
        var info = stat()
        savedFile = lstat(fileURL.path, &info) == 0 ? (state.overviewSelection, info) : nil
        overviewDirectoryTags = state.overviewDirectoryTags
        overviewRunningDirectories = state.overviewRunningDirectories
        let updated = state.general
        if updated != general { general = updated }
        installReading(state.applicationCollectionReading)
        return result
    }

    private func write(_ state: SavedState, in directory: URL) throws {
        let data = try JSONEncoder().encode(state)
        let temporary = directory.appendingPathComponent(".desktop-preferences.\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path])
        }
        guard rename(temporary.path, fileURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
