import AppKit
import ApplicationServices

// A real accessibility client connects to the isolated process. It never
// presses a control, sets a focused element or changes system preferences.
let workspace = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let binary = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
let root = workspace.deletingLastPathComponent()
let evidence = workspace.appending(path: "evidence")
enum ProbeError: Error { case untrusted, wrongProcess, timedOut(String) }

func waitForFile(_ url: URL) throws {
    let end = Date().addingTimeInterval(120)
    while !FileManager.default.fileExists(atPath: url.path) {
        guard Date() < end else { throw ProbeError.timedOut(url.lastPathComponent) }
        Thread.sleep(forTimeInterval: 0.05)
    }
}

func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success ? value : nil
}

func observe(_ app: AXUIElement) -> [String: [String]] {
    var nodes = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    var roles = [String: [String]]()
    var visited = Set<AXUIElement>()
    while let node = nodes.popLast() {
        guard visited.insert(node).inserted else { continue }
        if let id = attribute(node, kAXIdentifierAttribute) as? String,
           id == "moku-capsule" || id.hasPrefix("moku-conversation") {
            roles[id, default: []].append(attribute(node, kAXRoleAttribute) as? String ?? "")
        }
        nodes += attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    return roles
}

do {
    guard AXIsProcessTrusted() else { throw ProbeError.untrusted }
    let identity = root.appending(path: "runtime-isolation.json")
    try waitForFile(identity)
    let info = try JSONSerialization.jsonObject(with: Data(contentsOf: identity)) as? [String: Any]
    guard let pid = info?["pid"] as? Int32,
          NSRunningApplication(processIdentifier: pid)?.executableURL?.resolvingSymlinksInPath() == binary else {
        throw ProbeError.wrongProcess
    }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 2)
    for phase in ["folded", "reading"] {
        try waitForFile(evidence.appending(path: "ax-\(phase).request"))
        let end = Date().addingTimeInterval(8)
        while true {
            let roles = observe(app)
            let ready = phase == "folded" ? roles["moku-capsule"] != nil
                : roles["moku-conversation-earlier"]?.contains(kAXButtonRole) == true
            if ready || Date() >= end {
                let passed = ready && (phase == "folded"
                    ? roles.keys.allSatisfy { !$0.hasPrefix("moku-conversation") }
                    : roles["moku-conversation"] != nil && roles["moku-conversation-message"] != nil)
                let result: [String: Any] = ["passed": passed, "roles": roles]
                try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                    .write(to: evidence.appending(path: "ax-\(phase).json"), options: .atomic)
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
    // Keep the client attached through the remaining native interactions.
    while NSRunningApplication(processIdentifier: pid)?.isTerminated == false { Thread.sleep(forTimeInterval: 0.5) }
} catch {
    print("Conversation accessibility probe failed: \(error)")
    exit(1)
}
