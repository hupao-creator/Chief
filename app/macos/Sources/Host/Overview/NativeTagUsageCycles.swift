import Foundation

/// Reference-counts one tag usage cycle across duplicate SwiftUI presentations
/// (for example, both `ViewThatFits` candidates). The first actual visible
/// instance logs; the last one to disappear ends the cycle so re-presentation
/// can count again. Keys include active state, so a meaningful status change
/// starts a new visible state without repeating unchanged layout updates.
@MainActor
final class NativeTagUsageCycles {
    struct Key: Hashable {
        let surface: String
        let id: String
        let emoji: String
        let active: Bool
    }

    static let shared = NativeTagUsageCycles()
    private var counts: [Key: Int] = [:]

    func begin(_ key: Key) -> Bool {
        let count = counts[key, default: 0]
        counts[key] = count + 1
        return count == 0
    }

    func end(_ key: Key) {
        guard let count = counts[key] else { return }
        if count <= 1 { counts.removeValue(forKey: key) } else { counts[key] = count - 1 }
    }
}
