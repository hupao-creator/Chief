import Darwin
import Foundation
import ChiefCore

/// A stamp belongs to the path before a read. Comparing it again before publication
/// prevents a slow read from acknowledging a newer atomic replacement.
struct OverviewReadingFile: Equatable, Sendable {
    let url: URL
    private let device: Int32
    private let inode: UInt64
    private let size: Int64
    private let seconds: Int
    private let nanoseconds: Int

    init(_ url: URL) {
        self.url = url
        var info = stat()
        // A missing path also has an identity so the first creation invalidates it.
        if lstat(url.path, &info) != 0 { info = stat() }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_ctimespec.tv_sec
        nanoseconds = info.st_ctimespec.tv_nsec
    }

    var isCurrent: Bool { self == Self(url) }
}

struct OverviewReadingInputs: Sendable {
    var receipts: OverviewReadingFile?
    var visits: OverviewReadingFile?
    var preferences: OverviewReadingFile?
    var isEmpty: Bool { receipts == nil && visits == nil && preferences == nil }

    func load() -> OverviewSharedReading {
        OverviewSharedReading(
            names: receipts.map { file in Result { try NativeThreadReadHistory.readReceiptNames(at: file.url) } },
            visits: visits.map { file in Result { try NativeThreadReadHistory.readRecentAgentReads(at: file.url) } },
            reading: preferences.map { file in Result { try DesktopPreferences.readApplicationCollectionReading(at: file.url) } })
    }
}

struct OverviewSharedReading: Sendable {
    var names: Result<Set<String>, Error>?
    var visits: Result<[JSONText: Double], Error>?
    var reading: Result<[String: ApplicationCollectionReading], Error>?
}
