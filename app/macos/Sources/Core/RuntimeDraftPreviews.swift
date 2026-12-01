import Darwin
import Foundation

/// A preview belongs to one draft scope. Its digest is immutable, including
/// while a pending send and editable successor both refer to it.
struct RuntimeDraftPreviews {
    let manifest: URL
    private var directory: URL { manifest.deletingPathExtension().appendingPathExtension("previews") }
    private static let maximumBytes = 192 * 1024
    private static let reference: JSONText = "nativeDraftPreview"

    private func chips(_ value: JSONValue) -> [JSONValue] {
        (value["attachments"]?.arrayValue ?? []) + (value["pendingSend"]?["attachments"]?.arrayValue ?? [])
    }

    func hasInlinePreviews(_ value: JSONValue) -> Bool { chips(value).contains { $0["preview"] != nil } }

    private func file(_ digest: String) -> URL {
        directory.appendingPathComponent(digest + ".preview")
    }

    private func validDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func store(_ value: JSONValue) throws -> JSONValue {
        try mapAttachments(value) { chip in
            guard let encoded = chip["preview"]?.stringValue,
                  encoded.utf8.count <= Self.maximumBytes / 3 * 4,
                  let data = Data(base64Encoded: encoded) else { return chip }
            let digest = RuntimePrivateFile.key(data)
            let url = file(digest)
            // Repair an incomplete or damaged preview when its bytes are available.
            try RuntimePrivateFile.prepareDirectory(manifest.deletingLastPathComponent())
            try RuntimePrivateFile.prepareDirectory(directory)
            if (try? RuntimePrivateFile.read(url, maximumBytes: Self.maximumBytes)) != data {
                try RuntimePrivateFile.write(data, to: url)
            }
            var fields = chip
            fields["preview"] = nil
            fields[Self.reference] = .text(digest)
            return fields
        }
    }

    func restore(_ value: JSONValue) -> JSONValue {
        mapAttachments(value) { chip in
            guard let stored = chip[Self.reference] else { return chip }
            var fields = chip
            fields[Self.reference] = nil
            // Previews are optional display data. The text and staged-file
            // identity stay recoverable even if a preview file has gone missing.
            if let digest = stored.stringValue, validDigest(digest),
               (try? RuntimePrivateFile.checkDirectory(directory)) != nil,
               let data = try? RuntimePrivateFile.read(file(digest), maximumBytes: Self.maximumBytes),
               RuntimePrivateFile.key(data) == digest {
                fields["preview"] = .text(data.base64EncodedString())
            }
            return fields
        }
    }

    /// Called under the collector's exclusive gate, after publication. A new
    /// owner of the same scope cannot race the unlink. Only this scope’s directory is visited.
    func prune(keeping value: JSONValue) {
        let keep = Set(chips(value).compactMap { $0.objectValue?[Self.reference]?.stringValue })
        guard (try? RuntimePrivateFile.checkDirectory(directory)) != nil,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasSuffix(".preview") {
            let digest = String(name.dropLast(".preview".count))
            if validDigest(digest), !keep.contains(digest) { _ = unlink(file(digest).path) }
        }
        if keep.isEmpty { _ = rmdir(directory.path) }
    }

    private func mapAttachments(_ value: JSONValue,
                                _ transform: ([JSONText: JSONValue]) throws -> [JSONText: JSONValue]) rethrows -> JSONValue {
        func mapContents(_ contents: inout [JSONText: JSONValue]) throws {
            guard let chips = contents["attachments"]?.arrayValue else { return }
            contents["attachments"] = .array(try chips.map { chip in
                guard let fields = chip.objectValue else { return chip }
                return .object(try transform(fields))
            })
        }
        guard var fields = value.objectValue else { return value }
        try mapContents(&fields)
        if var pending = fields["pendingSend"]?.objectValue {
            try mapContents(&pending)
            fields["pendingSend"] = .object(pending)
        }
        return .object(fields)
    }
}
