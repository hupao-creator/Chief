import Foundation
import Testing
@testable import ChiefPluginUI

private struct ScrollCase: Codable {
    // Distances in quarter points include motion smaller than the follow tolerance.
    var viewport: Int
    var headroom: Int
    var inset: Int
    var pull: Int
    var history: Int

    init(seed: UInt64) {
        var random = SplitMix64(seed: seed)
        viewport = random.integer(400...8000)
        headroom = random.integer(0...16000)
        inset = random.integer(0...400)
        pull = random.integer(1...1024)
        history = random.integer(0...1) == 0 ? random.integer(1...4) : random.integer(5...8000)
    }

    func geometry(gap: Int, extraInset: Int = 0) -> TimelineGeometry {
        let end = headroom + history
        let topInset = CGFloat(inset + extraInset) / 4
        return TimelineGeometry(contentOffset: CGFloat(end - gap) / 4 - topInset, insetTop: topInset,
                                height: CGFloat(end + viewport) / 4, viewport: CGFloat(viewport) / 4)
    }

    var violation: String? {
        let bottom = geometry(gap: 0)
        let stretched = geometry(gap: -pull)
        let recoiling = geometry(gap: -(pull / 2))
        let reading = geometry(gap: history)
        guard stretched.followsUserScroll(from: bottom, wasFollowing: true),
              recoiling.followsUserScroll(from: stretched, wasFollowing: true),
              bottom.followsUserScroll(from: recoiling, wasFollowing: true) else { return "released during recoil" }
        guard !reading.followsUserScroll(from: bottom, wasFollowing: true),
              !reading.followsUserScroll(from: stretched, wasFollowing: true) else { return "followed into history" }
        guard !geometry(gap: history, extraInset: 1).followsUserScroll(from: reading, wasFollowing: false)
        else { return "resumed at the same reading position" }
        if history > 5 {
            let outside = geometry(gap: 5)
            guard !outside.followsUserScroll(from: reading, wasFollowing: false),
                  geometry(gap: 4).followsUserScroll(from: outside, wasFollowing: false)
            else { return "resumed outside the return tolerance or missed its edge" }
        }
        guard bottom.followsUserScroll(from: reading, wasFollowing: false),
              stretched.followsUserScroll(from: reading, wasFollowing: false) else { return "missed return to bottom" }
        return nil
    }

    func reduced(preserving failure: String) -> Self {
        var best = self
        let minima: [(WritableKeyPath<Self, Int>, Int)] = [
            (\.viewport, 400), (\.headroom, 0), (\.inset, 0), (\.pull, 1), (\.history, 1)
        ]
        for (dimension, minimum) in minima {
            var candidate = best
            candidate[keyPath: dimension] = minimum
            if candidate.violation == failure { best = candidate }
        }
        return best
    }
}

struct NativeTimelineFollowProperties {
    @Test func followTracksDocumentTravel() throws {
        let budget = try PropertyBudget(defaultCases: 480)
        let replay = try propertyReplay(ScrollCase.self)
        let inputs = replay.map { [$0] } ?? (0..<budget.cases).map { ScrollCase(seed: budget.seed &+ UInt64($0)) }
        for (index, input) in inputs.enumerated() {
            if let failure = input.violation {
                try propertyEvidence(input, name: "original.json")
                let reduced = input.reduced(preserving: failure)
                try propertyEvidence(reduced, name: "reduced.json")
                Issue.record(Comment(rawValue: "PBT-TIMELINE-FOLLOW seed=\(budget.seed &+ UInt64(index)) \(failure) reduced=\(reduced)"))
                return
            }
        }
        print("PBT PASS PBT-TIMELINE-FOLLOW seed=\(budget.seed) cases=\(inputs.count) replay=\(replay != nil)")
    }
}
