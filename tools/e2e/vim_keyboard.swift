import AppKit
import ApplicationServices

func stop(_ reason: String, _ status: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(status)
}

NSApplication.shared.setActivationPolicy(.prohibited)
let args = CommandLine.arguments
guard args.count == 4, let pid = Int32(args[1]), let app = NSRunningApplication(processIdentifier: pid)
else { stop("Isolated application process is unavailable", 2) }
guard app.bundleIdentifier == "com.chief.e2e." + args[3],
      app.bundleURL?.resolvingSymlinksInPath().path == URL(fileURLWithPath: args[2]).resolvingSymlinksInPath().path
else { stop("Application identity differs: " + (app.bundleURL?.path ?? "no bundle"), 2) }
guard AXIsProcessTrusted() && CGPreflightPostEventAccess()
else { stop("System input permissions: accessibility=\(AXIsProcessTrusted()) postEvent=\(CGPreflightPostEventAccess())", 2) }
let owner = AXUIElementCreateApplication(pid)
func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success ? value : nil
}

func focusedWindow() -> AXUIElement {
    guard let raw = attribute(owner, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID()
    else { stop("Missing focused test window", 2) }
    return raw as! AXUIElement
}

func frame(_ node: AXUIElement) -> CGRect? {
    guard let origin = attribute(node, kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
          let size = attribute(node, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, extent = CGSize.zero
    guard AXValueGetValue(origin as! AXValue, .cgPoint, &point),
          AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
    return CGRect(origin: point, size: extent)
}

func click(_ node: AXUIElement) {
    guard let bounds = frame(focusedWindow()), let control = frame(node) else { stop("Missing pointer geometry") }
    let point = CGPoint(x: control.midX, y: control.midY)
    guard bounds.contains(point) else { stop("Control outside workspace") }
    for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        var target: AXUIElement?, targetPID: pid_t = 0
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &target) == .success,
              let target, AXUIElementGetPid(target, &targetPID) == .success, targetPID == pid else {
            stop("Isolated workspace does not own the pointer target", 2)
        }
        guard let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState),
                                  mouseType: kind, mouseCursorPosition: point, mouseButton: .left) else { stop("Missing mouse event") }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
    }
    print("[\(point.x),\(point.y)]")
}

func inspect(_ press: String?, dump: Bool = false, clickID: String? = nil) {
    let windows = attribute(owner, kAXWindowsAttribute) as? [AXUIElement] ?? []
    var nodes = windows
    var index = 0
    var found = [[String: String]]()
    while index < nodes.count, index < 2500 {
        let node = nodes[index]
        index += 1
        var id = attribute(node, kAXIdentifierAttribute) as? String ?? ""
        let role = attribute(node, kAXRoleAttribute) as? String ?? ""
        let value = attribute(node, kAXValueAttribute) as? String ?? ""
        // SwiftUI propagates the outer canvas card's identifier to its controls.
        // The number remains the native button's accessible value in every host.
        if role == kAXButtonRole && !value.isEmpty && value.allSatisfy({ $0.isASCII && $0.isNumber }) {
            id = "vim-number-" + value
        }
        if let clickID, id == clickID {
            click(node)
            return
        }
        if dump || id.hasPrefix("vim-number-") || id.hasPrefix("report-source-") || id == "sidecard-toggle-report-executions" {
            let title = [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute].compactMap {
                attribute(node, $0) as? String
            }.first { !$0.isEmpty } ?? ""
            found.append(["id": id, "title": title, "role": role, "value": value])
            if press == id {
                guard AXUIElementPerformAction(node, kAXPressAction as CFString) == .success else { stop("AXPress failed: " + id) }
                print("true")
                return
            }
        }
        nodes += attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    if let clickID { stop("Missing pointer target: " + clickID) }
    if let press { stop("Missing mounted control: " + press) }
    let data = try! JSONSerialization.data(withJSONObject: found)
    print(String(decoding: data, as: UTF8.self))
}

func menuShortcuts() {
    guard let raw = attribute(owner, kAXMenuBarAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID()
    else { stop("Isolated application menu is unavailable") }
    var pending = [raw as! AXUIElement]
    var shortcuts = [[String: String]]()
    while let item = pending.popLast() {
        if let key = attribute(item, kAXMenuItemCmdCharAttribute) as? String, !key.isEmpty {
            shortcuts.append(["key": key, "title": attribute(item, kAXTitleAttribute) as? String ?? "",
                "enabled": (attribute(item, kAXEnabledAttribute) as? Bool) == true ? "true" : "false",
                "modifiers": String(attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0)])
        }
        pending += attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    print(String(decoding: try! JSONSerialization.data(withJSONObject: shortcuts), as: UTF8.self))
}

func post(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, modifier: Bool = false, text: String? = nil) {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { stop("CGEvent unavailable") }
    if modifier { event.type = .flagsChanged }
    event.flags = flags
    if let text {
        let units = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    }
    event.postToPid(pid)
    RunLoop.current.run(until: Date().addingTimeInterval(0.04))
}

let codes: [String: CGKeyCode] = ["0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26,
    "8": 28, "9": 25, "h": 4, "j": 38, "k": 40, "l": 37, "g": 5, "d": 2, "u": 32, "i": 34, "c": 8,
    "q": 12, ",": 43, "esc": 53, "return": 36, "left": 123, "right": 124, "?": 44]

// One nonactivating driver owns the entire gesture. Spawning a new AppKit
// process between modifier-down and key-down can take the key window away.
while let line = readLine() {
    guard let fields = try? JSONDecoder().decode([String].self, from: Data(line.utf8)),
          let op = fields.first else { stop("Malformed driver operation") }
    if !app.isActive {
        _ = app.activate(options: [.activateAllWindows])
        let deadline = Date().addingTimeInterval(1)
        while !app.isActive && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }
    guard app.isActive else { stop("Isolated application could not become frontmost", 2) }
    if attribute(owner, kAXFocusedWindowAttribute) == nil,
       let window = (attribute(owner, kAXWindowsAttribute) as? [AXUIElement])?.first {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
    switch op {
    case "fullscreen" where fields.count == 2:
        let wanted = fields[1] == "on"
        let result = AXUIElementSetAttributeValue(focusedWindow(), "AXFullScreen" as CFString,
                                                  wanted ? kCFBooleanTrue : kCFBooleanFalse)
        guard result == .success else { stop("Could not toggle native full screen") }
        print("true")
    case "is-fullscreen":
        print(attribute(focusedWindow(), "AXFullScreen") as? Bool == true ? "true" : "false")
    case "window-focused": print(attribute(owner, kAXFocusedWindowAttribute) == nil ? "false" : "true")
    case "click" where fields.count == 2: inspect(nil, clickID: fields[1])
    case "menu": menuShortcuts()
    case "list": inspect(nil)
    case "dump": inspect(nil, dump: true)
    case "editor":
        let raw = attribute(owner, kAXFocusedUIElementAttribute)
        var editor = [String: String]()
        if let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let node = raw as! AXUIElement
            let role = attribute(node, kAXRoleAttribute) as? String ?? ""
            if role == kAXTextAreaRole || role == kAXTextFieldRole {
                editor = ["value": attribute(node, kAXValueAttribute) as? String ?? ""]
            }
        }
        print(String(decoding: try! JSONSerialization.data(withJSONObject: editor), as: UTF8.self))
    case "press" where fields.count == 2: inspect(fields[1])
    case "hold", "release":
        let down = op == "hold"
        post(55, down: down, flags: down ? .maskCommand : [], modifier: true)
        if down { RunLoop.current.run(until: Date().addingTimeInterval(0.36)) }
        print("true")
    case "shortcut":
        guard fields.count == 2, let code = codes[fields[1]] else { stop("Expected shortcut key") }
        post(55, down: true, flags: .maskCommand, modifier: true)
        post(code, down: true, flags: .maskCommand)
        post(code, down: false, flags: .maskCommand)
        post(55, down: false, flags: [], modifier: true)
        print("true")
    case "key", "command-key":
        guard fields.count == 2 else { stop("Expected test key") }
        let key = fields[1]
        guard let code = codes[key.lowercased()] else { stop("Unsupported test key") }
        var flags: CGEventFlags = op == "command-key" ? .maskCommand : []
        if key != key.lowercased() || key == "?" { flags.insert(.maskShift) }
        // Menu key equivalents use the physical event and its keyboard layout.
        let text = op == "key" && key.count == 1 ? key : nil
        post(code, down: true, flags: flags, text: text)
        post(code, down: false, flags: flags, text: text)
        print("true")
    default: stop("Unknown test operation")
    }
    fflush(stdout)
}
