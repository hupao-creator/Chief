import Observation
import SwiftUI

/// A native canvas updates this value without replacing the card's SwiftUI root.
@MainActor @Observable
public final class ThreadCardAnimationVisibility {
    public var isVisible: Bool
    public init(isVisible: Bool = true) { self.isVisible = isVisible }
}

private struct ThreadCardCloudAnimationsEnabledKey: EnvironmentKey {
    static let defaultValue = true
}
private struct ThreadCardAnimationVisibilityKey: EnvironmentKey {
    static let defaultValue: ThreadCardAnimationVisibility? = nil
}
private struct ThreadCardNativeDecorationsEnabledKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    /// The workspace pauses drawing while the overview or document is hidden.
    var threadCardCloudAnimationsEnabled: Bool {
        get { self[ThreadCardCloudAnimationsEnabledKey.self] }
        set { self[ThreadCardCloudAnimationsEnabledKey.self] = newValue }
    }
    /// Per-card viewport and window visibility, supplied by the native canvas.
    var threadCardAnimationVisibility: ThreadCardAnimationVisibility? {
        get { self[ThreadCardAnimationVisibilityKey.self] }
        set { self[ThreadCardAnimationVisibilityKey.self] = newValue }
    }
    /// Overview opts into native drawing; shared card consumers keep their renderer.
    var threadCardNativeDecorationsEnabled: Bool {
        get { self[ThreadCardNativeDecorationsEnabledKey.self] }
        set { self[ThreadCardNativeDecorationsEnabledKey.self] = newValue }
    }
}
