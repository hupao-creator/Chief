import Darwin
import Foundation

@_silgen_name("reading_cache_process_writes")
private func processWrites(_ bytes: UnsafeMutablePointer<UInt64>) -> Int32

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message) }
}

private func writtenBytes() throws -> UInt64 {
    var result: UInt64 = 0
    try require(processWrites(&result) == 0, "process disk-write counter unavailable")
    return result
}

extension RuntimeClient {
    // The external peer is outside this replay. Install its acknowledged wire
    // identity; snapshots and patches enter through the production receiver.
    fileprivate func installWire() { contentResources["reader"]?.wireID = "wire" }
    fileprivate func currentPage() -> JSONValue? { contentResources["reader"]?.value }
    fileprivate func waitForFlush() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while readingCacheTask != nil {
            try require(ContinuousClock.now < deadline, "scheduled reading flush timed out")
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(!readingStateDirty && readingContentDirty.isEmpty, "cache publication failed")
    }
}

private let recordCount = 58

private func paragraph(seed: Int, length: Int) -> String {
    var rng = UInt32(truncatingIfNeeded: seed)
    var bytes = [UInt8]()
    bytes.reserveCapacity(length)
    for _ in 0..<length {
        rng = rng &* 1664525 &+ 1013904223
        bytes.append(65 + UInt8((rng >> 16) % 26))
    }
    return String(decoding: bytes, as: UTF8.self)
}

private func record(_ index: Int, revision: Int, title: String) -> JSONValue {
    runtimeObject(["id": .text("thread-\(index)"), "revision": .integer(revision), "title": .text(title),
                   "harnessId": .text("codex"), "observation":runtimeObject(["excerpt": .text(paragraph(seed: index, length: 31_000))])])
}

private let applications = (0..<9).map { index in
    runtimeObject(["id": .text("app-\(index)"), "view": .text(paragraph(seed: 100+index, length: 2_700))])
}

private func snapshot(_ rows: [JSONValue], revision: Int) -> JSONValue {
    runtimeObject(["revision": .integer(revision), "defaultCwd": .text("/project"), "threads": .array(rows),
                   "executions": .array([]), "settings": runtimeObject([:]), "settingsRevision": .integer(1),
                   "applicationThreads": .array(applications)])
}

private func page(history: [JSONValue], answer: String) -> JSONValue {
    runtimeObject(["kind": .text("codex"), "nonempty": .bool(true),
                   "state": runtimeObject(["turns": .array(history + [runtimeObject(["answer": .text(answer)])])])])
}

private func emit(_ sample: [String: Any]) throws {
    print(String(decoding: try JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys]), as: UTF8.self))
}

@main
struct ReadingCacheReplay {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        if CommandLine.arguments.dropFirst(2) == ["--metadata-only"] {
            try checkMetadataReplacement(root)
            return
        }
        let profile = try RuntimeProfile(dataDirectory: root, homeDirectory: root)
        let store = RuntimeOfflineStore(storageDirectory: root, hostID: nil)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let url = store.directory.appendingPathComponent("state.json")
        var records = (0..<recordCount).map { record($0, revision: 1, title: "ready") }
        let initial = snapshot(records, revision: 1)
        // Write the distributed v1 envelope independently of the current writer.
        let seed = runtimeObject(["version": .integer(1), "hostID": .text("local"), "value": initial])
        try seed.encodedData().write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let history = (0..<158).map { runtimeObject(["answer": .text(paragraph(seed: 200+$0, length: 8192))]) }
        var answer = "active"
        let client = RuntimeClient(profile: profile)
        try require(await client.snapshot() == initial, "legacy catalog lost on cold open")
        _ = try await client.subscribeThreadContent(threadId: "thread-57", scope: .thread, subscriptionId: "reader")
        await client.installWire()
        try await client.receiveContent(runtimeObject(["type": .text("snapshot"), "subscriptionId": .text("wire"),
            "revision": .integer(1), "value": page(history: history, answer: answer)]))
        try await client.waitForFlush()
        let files = try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
        guard let contentURL = files.first(where: { $0.lastPathComponent.hasPrefix("content-") })
        else { throw Failure("missing content file") }
        for step in 2...9 {
            let close = step == 9
            let usage = try writtenBytes()
            let indices = [0, recordCount/2, recordCount-1, 0, 0, recordCount-1, 0, recordCount/2]
            let index = indices[step - 2]
            let title = step == 6 ? "a longer title" : (step.isMultiple(of: 2) ? "awake" : "ready")
            records[index] = record(index, revision: step, title: title)
            try await client.acceptMutation(runtimeObject(["type": .text("state-patched"),
                "revision": .integer(step), "baseRevision": .integer(step-1),
                "threads": runtimeObject(["upserts": .array([records[index]]), "removedIds": .array([])])]))
            let fragment = paragraph(seed: step, length: 256)
            let delta = runtimeObject(["op": .text("text"), "path": .array([.text("state"), .text("turns"),
                .integer(history.count), .text("answer")]), "index": .integer(answer.utf16.count),
                "deleteCount": .integer(0), "text": .text(fragment)])
            answer += fragment
            try await client.receiveContent(runtimeObject(["type": .text("patch"), "subscriptionId": .text("wire"),
                "baseRevision": .integer(step-1), "revision": .integer(step), "patch": .array([delta])]))
            if close { await client.close() } else { try await client.waitForFlush() }
            let used = try writtenBytes() - usage
            let catalogData = try Data(contentsOf: url)
            let contentData = try Data(contentsOf: contentURL)
            for file in [url, contentURL] {
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                try require(attributes[.posixPermissions] as? Int == 0o600, "published cache is not private")
            }
            let catalog = try JSONValue(data: catalogData)
            let content = try JSONValue(data: contentData)
            try require(catalog["version"]?.intValue == 1 && catalog["hostID"]?.stringValue == "local"
                && catalog["value"] == snapshot(records, revision: step), "catalog differs at \(step)")
            try require(content["version"]?.intValue == 1 && content["hostID"]?.stringValue == "local"
                && content["value"] == page(history: history, answer: answer), "reading content differs at \(step)")
            try emit(["step":step, "publication":close ? "close" : "timer", "changedRow": index, "stateBytes":catalogData.count,
                      "contentBytes":contentData.count, "processWrites":used])
        }
        let cold = RuntimeClient(profile: profile)
        try require(await cold.snapshot() == snapshot(records, revision: 9), "cold catalog lost last edit")
        _ = try await cold.subscribeThreadContent(threadId: "thread-57", scope: .thread, subscriptionId: "reader")
        try require(await cold.currentPage() == page(history: history, answer: answer), "cold reading lost last edit")
        let settledCatalog = try Data(contentsOf: url)
        let settledContent = try Data(contentsOf: contentURL)
        let activityStart = try writtenBytes()
        try await cold.acceptMutation(runtimeObject(["type": .text("state-patched"), "baseRevision": .integer(9),
                                                     "revision": .integer(10)]))
        try require(await cold.readingCacheTask == nil, "activity-only mutation scheduled a cache flush")
        try require(try Data(contentsOf: url) == settledCatalog, "activity-only mutation replaced the offline state")
        let activityBytes = try writtenBytes() - activityStart
        try emit(["control": "activityOnly", "processWrites": activityBytes])
        await cold.installWire()
        let oldDate = Date(timeIntervalSince1970: 1_000)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: contentURL.path)
        let duplicateStart = try writtenBytes()
        try await cold.receiveContent(runtimeObject(["type": .text("snapshot"), "subscriptionId": .text("wire"),
            "revision": .integer(1), "value": page(history: history, answer: answer)]))
        try await cold.waitForFlush()
        let duplicateBytes = try writtenBytes() - duplicateStart
        try require(try Data(contentsOf: contentURL) == settledContent, "equal snapshot changed the reading body")
        let date = try contentURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try require((date ?? .distantPast) > oldDate, "equal snapshot was not refreshed for cache eviction")
        try emit(["control": "equalContent", "processWrites": duplicateBytes, "contentBytes": settledContent.count])
        await cold.close()
        try checkRevisionFence(store)
        try await checkAtomicReads(store)
        try checkMetadataReplacement(root)
    }

    private static func checkMetadataReplacement(_ root: URL) throws {
        let attributes = ["user.chief-cache-replay", "com.apple.ResourceFork"]
        let value = paragraph(seed: 517, length: 128 * 1024)
        var retained: [String] = []
        for (index, attribute) in attributes.enumerated() {
            let store = RuntimeOfflineStore(storageDirectory: root.appendingPathComponent("metadata-\(index)"), hostID: nil)
            try store.saveContent(.text(value), thread: "probe", scope: .thread, sourceRevision: 1)
            let files = try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
            guard files.count == 1, let file = files.first else { throw Failure("missing published cache entry") }
            let marker = Data([1, 2, 3, 4])
            let created = marker.withUnsafeBytes {
                setxattr(file.path, attribute, $0.baseAddress, $0.count, 0, 0)
            }
            try require(created == 0 && getxattr(file.path, attribute, nil, 0, 0, 0) == marker.count,
                        "could not create attribute fixture: \(attribute), errno=\(errno)")
            let replacement = JSONValue.text(value + "!")
            try store.saveContent(replacement, thread: "probe", scope: .thread, sourceRevision: 2)
            let size = getxattr(file.path, attribute, nil, 0, 0, 0)
            if size >= 0 { retained.append(attribute) }
            else { try require(errno == ENOATTR, "attribute inspection failed: \(attribute), errno=\(errno)") }
            let body = try JSONValue(data: Data(contentsOf: file))
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            try require(body["version"]?.intValue == 1 && body["value"] == replacement
                && body["sourceRevision"]?.intValue == 2 && mode == 0o600, "replacement lost value, revision or mode")
        }
        try emit(["control": "replacedMetadata", "seeded": attributes, "retained": retained])
        if !retained.isEmpty { exit(3) }
    }

    private static func checkAtomicReads(_ store: RuntimeOfflineStore) async throws {
        let first = JSONValue.text(paragraph(seed: 700, length: 130_000))
        let second = JSONValue.text(paragraph(seed: 701, length: 145_000))
        try store.saveContent(first, thread: "atomic", scope: .thread, sourceRevision: 1)
        let reader = Task.detached {
            var reads = 0
            repeat {
                let value = store.content(thread: "atomic", scope: .thread)
                try require(value == first || value == second, "reader saw unpublished or torn cache bytes")
                reads += 1
            } while !Task.isCancelled
            return reads
        }
        for revision in 2...20 {
            try store.saveContent(revision.isMultiple(of: 2) ? second : first, thread: "atomic",
                                  scope: .thread, sourceRevision: revision)
        }
        reader.cancel()
        try require(try await reader.value > 1, "concurrent cold reader made insufficient progress")
    }

    private static func checkRevisionFence(_ store: RuntimeOfflineStore) throws {
        let other = RuntimeOfflineStore(storageDirectory: store.directory.deletingLastPathComponent(), hostID: nil)
        let value = JSONValue.text(paragraph(seed: 1, length: 100_000))
        try store.saveContent(value, thread: "fence", scope: .thread, sourceRevision: 100)
        try other.saveContent(.text("old"), thread: "fence", scope: .thread, sourceRevision: 99)
        try other.saveContent(.text("legacy"), thread: "fence", scope: .thread)
        try require(store.content(thread: "fence", scope: .thread) == value, "late replacement crossed revision fence")
        try other.saveContent(.text("short final value"), thread: "fence", scope: .thread, sourceRevision: 101)
        try require(store.content(thread: "fence", scope: .thread) == .text("short final value"), "short replacement failed")
    }
}
