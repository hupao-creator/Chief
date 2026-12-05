import CoreGraphics
import Foundation
import Observation
import ChiefPluginUI

/// The page and programmatic navigation share the same section and close gate.
@MainActor @Observable
public final class NativeSettingsNavigation {
    public static let defaultSection = "moku"
    static let incompleteEditError = "请补全当前模型配置后再关闭设置。"
    public var section: String
    public private(set) var focusRequest = 0
    public var mounted = false
    public var visit = UUID()
    public let interactions = NativeSettingsInteractions()
    public func interactionContext(section: String) -> NativeSettingsInteractionContext { .init(visit: visit, section: section) }
    public var returnRect = CGRect.zero

    public init(section: String = defaultSection) { self.section = section }

    func activeSection(in sections: [String]) -> String {
        sections.contains(section) ? section : Self.defaultSection
    }

    public static func sections(model: NativeSettingsModel, applications: [NativeApplicationSettingsSection]) -> [String] {
        let available = applications.filter { definition in
            model.plugins.first { $0.key == "extension:\(definition.owner)" }?.enabled != false
        }.map(\.id)
        let roles = ["tag.settings", "report.settings"].filter { available.contains($0) }
        return [defaultSection, "orchestration"] + roles + available.filter { !roles.contains($0) } + ["general"]
    }

    public func closeBlockReason(model: NativeSettingsModel) -> String? {
        if model.draft.firstInvalidField != nil { return "Settings contain an invalid field" }
        if model.draft.composing { return "Settings contain an active text composition" }
        if model.draft.incompleteEditorScope != nil { return "Settings contain an incomplete model configuration" }
        return nil
    }

    @discardableResult
    public func requestClose(model: NativeSettingsModel, onClose: (CGRect) -> Void) -> Bool {
        if let field = model.draft.firstInvalidField {
            section = field.hasPrefix("role.") ? "orchestration" : "moku"; focusRequest += 1
            return false
        }
        if let scope = model.draft.incompleteEditorScope {
            section = scope.hasPrefix("tag.settings") ? "tag.settings" : scope.hasPrefix("report.settings") ? "report.settings" : "moku"
            model.operationError = Self.incompleteEditError
            return false
        }
        model.operationError = nil
        guard model.draft.prepareClose() else { return false }
        model.roleCreation.reset()
        onClose(returnRect)
        return true
    }
}
