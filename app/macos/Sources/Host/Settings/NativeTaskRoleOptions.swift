import ChiefCore
import ChiefPluginUI
import Foundation

/// Match by the native provider and call identifier. A display name may
/// change across catalog refreshes, and two providers can offer the same ID.
struct TaskDispatchModel: Hashable {
    let provider: String?
    let model: String

    init?(_ value: JSONValue?) {
        guard let model = value?["model"]?.stringValue, !model.isEmpty else { return nil }
        self.model = model
        provider = value?["provider"]?.stringValue
    }

    var json: JSONValue {
        var fields: [JSONText: JSONValue] = ["model": .text(model)]
        if let provider { fields["provider"] = .text(provider) }
        return .object(fields)
    }
    var label: String { provider.map { $0 + " / " + model } ?? model }
    var selectionID: String {
        // Only a provider/model pair needs a separator. Percent-escape it in
        // the individual components so provider-local slash IDs stay distinct.
        func component(_ string: String) -> String {
            string.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "/", with: "%2F")
        }
        return provider.map { component($0) + "/" + component(model) } ?? model
    }
}

struct TaskCatalogModel: Identifiable {
    let id: TaskDispatchModel
    let thinking: [ThinkingOption]
    let tiers: [NativeSettingsOption]
    let startingOptions: JSONValue?
    let label: String
    init?(_ value: JSONValue, harness: String, locale: DesktopLocale) {
        guard let id = TaskDispatchModel(value) else { return nil }
        self.id = id
        if let name = value["name"]?.stringValue, !name.isEmpty, name != id.model { label = name + " (" + id.label + ")" }
        else { label = id.label }
        thinking = Self.thinkingOptions(in: value, harness: harness, locale: locale)
        tiers = harness == "codex" ? Self.serviceTiers(in: value, locale: locale) : []
        if harness == "agy" { startingOptions = id.json }
        else if let initial = thinking.first {
            var options = id.json.objectValue ?? [:]
            options.merge(initial.fields) { _, new in new }
            if harness == "codex" { options["serviceTier"] = .text("default") }
            startingOptions = .object(options)
        } else { startingOptions = nil }
    }
    struct ThinkingOption {
        let id: String
        let label: String
        let fields: [JSONText: JSONValue]
        func matches(_ options: JSONValue?) -> Bool {
            fields.allSatisfy { options?[$0.key.string] == $0.value }
        }
    }

    private static func thinkingOptions(in row: JSONValue, harness: String, locale: DesktopLocale) -> [ThinkingOption] {
        guard let capability = row["thinking"], let kind = capability["kind"]?.stringValue,
              ["fixed", "toggle", "effort"].contains(kind) else { return [] }
        let efforts = capability["efforts"]?.arrayValue?.compactMap(\.stringValue) ?? []
        func choice(_ mode: String, effort: String? = nil, native: String? = nil, field: JSONText? = nil) -> ThinkingOption {
            var thinking: [JSONText: JSONValue] = ["mode": .text(mode)]
            if let effort { thinking["effort"] = .text(effort) }
            var settings: [JSONText: JSONValue] = ["thinking": .object(thinking)]
            if let field, let native { settings[field] = .text(native) }
            let label: String
            switch mode {
            case "fixed": label = locale.text("模型默认", "Model default")
            case "on": label = locale.text("开启", "On")
            case "off": label = locale.text("关闭", "Off")
            default: label = effort ?? mode
            }
            return ThinkingOption(id: native ?? effort ?? mode, label: native ?? label, fields: settings)
        }

        if harness == "opencode", kind != "fixed" {
            return (row["variants"]?.arrayValue ?? []).compactMap { variant in
                guard let id = variant["id"]?.stringValue, id != "default",
                      let mode = variant["control"]?["mode"]?.stringValue else { return nil }
                return choice(mode, effort: variant["control"]?["effort"]?.stringValue, native: id, field: "variant")
            }
        }
        if harness == "pi" {
            return (row["dispatchThinking"]?.arrayValue ?? []).compactMap { mapping in
                guard let level = mapping["thinkingLevel"]?.stringValue else { return nil }
                if kind == "fixed", level == "off" { return choice("fixed", native: level, field: "thinkingLevel") }
                if kind == "toggle" { return choice(level == "off" ? "off" : "on", native: level, field: "thinkingLevel") }
                guard kind == "effort" else { return nil }
                if level == "off" {
                    return capability["canDisable"] == .bool(true) ? choice("off", native: level, field: "thinkingLevel") : nil
                }
                guard let effort = mapping["effort"]?.stringValue, efforts.contains(effort) else { return nil }
                return choice("effort", effort: effort, native: level, field: "thinkingLevel")
            }
        }
        switch kind {
        case "fixed": return [choice("fixed")]
        case "toggle": return [choice("off"), choice("on")]
        case "effort":
            var choices = efforts.map { choice("effort", effort: $0) }
            if capability["canDisable"] == .bool(true) { choices.append(choice("off")) }
            return choices
        default: return []
        }
    }

    private static func serviceTiers(in row: JSONValue, locale: DesktopLocale) -> [NativeSettingsOption] {
        let standard = NativeSettingsOption(id: "default", label: locale.text("标准", "Standard"))
        let others: [NativeSettingsOption] = (row["serviceTiers"]?.arrayValue ?? []).compactMap {
            guard let value = $0["value"]?.stringValue, value != "default" else { return nil }
            return NativeSettingsOption(id: JSONText(value), label: $0["displayName"]?.stringValue ?? value)
        }
        return [standard] + others
    }
}

func taskRoleIssue(_ role: JSONValue, in roles: [JSONValue], locale: DesktopLocale) -> String? {
    let name = (role["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let when = (role["whenToUse"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty || name.utf16.count > 128 { return locale.text("角色名称需为 1 至 128 个字符。", "Enter a role name of up to 128 characters.") }
    if roles.contains(where: { other in
        other["id"] != role["id"] && other["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(name) == .orderedSame
    }) { return locale.text("请使用不同的角色名称。", "Choose a unique role name.") }
    if when.isEmpty || when.utf16.count > 2_000 {
        return locale.text("请在 2,000 个字符内描述何时使用此角色。", "Describe when to use this role in up to 2,000 characters.")
    }
    if (role["instructions"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 12_000 {
        return locale.text("执行指令最多 12,000 个字符。", "Use up to 12,000 characters for the instructions.")
    }
    if TaskDispatchModel(role["options"]) == nil { return locale.text("请选择模型。", "Choose a model.") }
    return nil
}
