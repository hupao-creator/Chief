import Foundation
import ChiefCore

/// Decoration is never used as a selection, search, or membership identity.
public enum SemanticTagLabel {
    private static let emojis = Set(SemanticTagEmojiData.sequences.split(separator: "\n").map(String.init))

    public static func isValidEmoji(_ value: String) -> Bool { emojis.contains(value) }

    public static func display(name: String, emoji: String) -> String {
        "\(emoji) \(name)"
    }

    public static let fallbackEmoji = "🏷️"

    // Keep the original envelope for storage. Project each usable membership
    // and its decoration independently when reading an older catalog.
    static func names(_ json: JSONValue?) -> [JSONText] {
        (json?.arrayValue ?? []).compactMap {
            guard case .string(let name) = $0 else { return nil }
            return name
        }
    }

    static func decodeEmojis(_ json: JSONValue?, names: [JSONText]) -> [JSONText: JSONText] {
        let values = json?.objectValue ?? [:]
        var decorations: [JSONText: JSONText] = [:]
        for name in names {
            if case .string(let emoji) = values[name], isValidEmoji(emoji.string) {
                decorations[name] = emoji
            } else {
                decorations[name] = JSONText(fallbackEmoji)
            }
        }
        return decorations
    }
}
