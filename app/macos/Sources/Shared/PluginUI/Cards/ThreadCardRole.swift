import ChiefCore
import SwiftUI

public extension EnvironmentValues {
    @Entry var threadCardRole: JSONValue? = nil
}

/// Connected replay reads the label contributed by the currently mounted metadata row.
public struct ThreadCardBadgePreference: PreferenceKey {
    public static let defaultValue: JSONValue? = nil
    public static func reduce(value: inout JSONValue?, nextValue: () -> JSONValue?) {
        value = nextValue() ?? value
    }
}
