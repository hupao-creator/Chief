// Restored from b478a1f0e; Electron design provenance and adaptations: ../README.md.
/// The bounded display tail and original fixture text share a segment identity.
struct HistoricalReasoningContent: Equatable, Sendable {
    var text: String
    var sourceText: String
    var segmentKey: String
    var gaze: Bool
}
