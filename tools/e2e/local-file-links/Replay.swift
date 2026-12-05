import AppKit
import ChiefComposition
@testable import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import ChiefUI
import SwiftUI

struct Failure: Error, CustomStringConvertible { let description: String }

@MainActor
final class Replay {
    private let samples: URL
    let workspace: NativeWorkspaceModel
    let thread: HarnessThread
    let host: NativeHarnessHost
    let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 680, height: 720),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let requests: Requests
    private var results: [String] = []

    private final class Requests {
        var urls: [URL] = []
        var useNativeApp = false
        var completedNativeApp = false
    }

    init(samples: URL) async throws {
        self.samples = samples
        let sample = try JSONValue(data: Data(contentsOf: samples.appendingPathComponent("codex-local-files.json")))
        let profile = samples.appendingPathComponent("profile")
        let client = RuntimeClient(profile: try RuntimeProfile(dataDirectory: profile))
        let plugins = try NativePlugins.make()
        workspace = NativeWorkspaceModel(client: client, preferences: DesktopPreferences(directory: profile),
                                         plugins: plugins, locale: .english)
        let thread = try HarnessThread(id: "agent", harnessID: "codex", revision: 1, sessionState: .null,
            observation: ThreadPublicObservation(json: sample["observation"]!), cwd: JSONText(samples.path),
            settings: .object([:]), createdAt: 1, updatedAt: 2, title: "Synthetic file links", tags: [])
        self.thread = thread
        let store = await client.offlineStore
        try store.saveContent(sample["thread"]!, thread: thread.id, scope: .thread)
        let row = JSONText(sample["rowKey"]!.stringValue!)
        try store.saveContent(sample["turn"]!, thread: thread.id, scope: .turn(key: row))
        try store.saveContent(sample["execution"]!, thread: thread.id, scope: .execution(key: row))
        if let previous = sample["previous"] {
            try store.saveContent(previous["turn"]!, thread: thread.id, scope: .turn(key: "turn:previous"))
            try store.saveContent(previous["execution"]!, thread: thread.id, scope: .execution(key: "turn:previous"))
        }
        let requests = Requests()
        self.requests = requests
        let refused = NativeWorkspaceServices(workspace: workspace, openLocalInSystem: { url, configuration in
            guard !configuration.promptsUserIfNeeded else { throw Failure(description: "Launch Services can show an error dialog") }
            requests.urls.append(url)
            if url.pathExtension != "html" { throw CocoaError(.fileReadUnknown) }
        })
        host = NativeHarnessHost(client: client, registry: plugins.harnesses,
            currentThread: { $0 == thread.id ? thread : nil },
            callbacks: .init(openExternal: { [workspace] url in
                if requests.useNativeApp {
                    try await workspace.services.openExternal(url)
                    requests.completedNativeApp = true
                } else {
                    try await refused.openExternal(url)
                }
            }, openFollowUp: { _, _ in }, onError: { [workspace] in workspace.report($0) }))
        window.isReleasedWhenClosed = false
        window.title = "File links fixture"
    }

    func run() async throws {
        let events = await workspace.client.events()
        let feed = Task { for await event in events { host.receive(event) } }
        defer { feed.cancel(); window.close() }
        if CommandLine.arguments.contains("--execution-browser") {
            results = try await checkExecutionBrowser()
        } else {
            try await checkLocalFiles(nativeWorkbook: CommandLine.arguments.contains("--native-workbook"))
        }
        try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted])
            .write(to: URL(fileURLWithPath: "evidence/results.json"), options: .atomic)
        await workspace.client.close()
    }

    private func checkLocalFiles(nativeWorkbook: Bool) async throws {
        mount(.execution("run"))
        try await checkReveal("Workbook", file: "工作簿 sample.xlsx")
        try await checkReveal("Unknown", file: "unsupported.chief-no-handler")
        try await checkReveal("Folder", file: "folder")
        try await checkError("Missing", contains: "couldn’t be found")
        try await checkError("Restricted", contains: "doesn’t have permission")
        try await checkError("Invalid HTML", contains: "readable HTML file")
        try await checkError("Pipe", contains: "can’t be opened as a file or folder")
        try await click("HTML")
        try await wait("HTML handoff") { self.requests.urls.last?.pathExtension == "html" }
        guard requests.urls.last?.query == "mode=sample", requests.urls.last?.fragment == "section",
              workspace.operationError == nil else { throw Failure(description: "HTML address or fragment changed") }
        results.append("HTML address, query and fragment reach the system handoff")
        // The main Agent reading presentation uses the same host services.
        mount(.main(excludedExecutionIDs: []))
        try await checkReveal("CSV", file: "数据 sample.csv")
        if nativeWorkbook {
            let file = samples.appendingPathComponent("工作簿 sample.xlsx")
            guard let app = NSWorkspace.shared.urlForApplication(toOpen: file),
                  let expectedBundle = Bundle(url: app)?.bundleIdentifier else {
                throw Failure(description: "No default workbook app is registered")
            }
            requests.useNativeApp = true
            try await click("Workbook")
            try await wait("native handoff to \(expectedBundle)") {
                self.requests.completedNativeApp && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == expectedBundle
            }
            results.append("Native workbook handoff accepted by \(expectedBundle)")
        }
    }

    private func mount(_ presentation: HarnessConversationPresentation) {
        window.contentView = NSHostingView(rootView: host.conversation(input: .init(thread: thread),
            presentation: presentation, routes: .init(), onIndexChange: { _ in })
            .environment(\.locale, Locale(identifier: "en")).environment(\.scenePhase, .active))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func link(_ label: String, from view: NSView) -> (NSTextView, NSRange, URL)? {
        if let text = view as? NSTextView, let storage = text.textStorage, text.string == label,
           let url = storage.attribute(.link, at: 0, effectiveRange: nil) as? URL {
            return (text, NSRange(location: 0, length: storage.length), url)
        }
        for child in view.subviews {
            if let found = link(label, from: child) { return found }
        }
        return nil
    }

    func focusWindow() async throws {
        let pid = NSRunningApplication.current.processIdentifier
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            // Finder's reveal can keep the replay in the background after a
            // cooperative AppKit activation request. Reopen this staged app
            // through Launch Services and require the same running instance.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.addsToRecentItems = false
            let application = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                                                            configuration: configuration)
            guard application.processIdentifier == pid else {
                throw Failure(description: "Replay activation returned another process")
            }
        }
        window.makeKeyAndOrderFront(nil)
        try await wait("The replay window did not become key") {
            self.window.isKeyWindow && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
    }

    private func click(_ label: String) async throws {
        try await focusWindow()
        try await wait("mounted Markdown link: \(label)") { self.link(label, from: self.window.contentView!) != nil }
        guard let (text, range, url) = link(label, from: window.contentView!) else {
            throw Failure(description: "Missing Markdown link: \(label)")
        }
        let handled = text.delegate?.textView?(text, clickedOnLink: url, at: range.location)
        guard handled == true else { throw Failure(description: "TextKit link action was not handled") }
    }

    private func checkError(_ label: String, contains: String) async throws {
        workspace.dismissOperationError()
        let initialRequests = requests.urls.count
        try await click(label)
        try await wait(label) { self.workspace.operationError != nil }
        guard workspace.operationError?.contains(contains) == true, requests.urls.count == initialRequests else {
            throw Failure(description: "\(label): \(workspace.operationError ?? "missing error")")
        }
        results.append("\(label): \(workspace.operationError!)")
        workspace.dismissOperationError()
    }

    private func checkReveal(_ label: String, file: String) async throws {
        let initialRequests = requests.urls.count
        try await click(label)
        try await wait("Finder activation for \(label)") {
            self.requests.urls.count > initialRequests
                && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
        }
        guard requests.urls.last?.path == samples.appendingPathComponent(file).path else {
            throw Failure(description: "Unexpected handoff path for \(label): \(requests.urls.last?.path ?? "none")")
        }
        guard workspace.operationError == nil else {
            throw Failure(description: "Unexpected error for \(label): \(workspace.operationError!)")
        }
        results.append("\(label): Finder activated without an operation error")
    }

    func wait(_ reason: String, until predicate: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            if try predicate() { return }
            try await Task.sleep(for: .milliseconds(30))
        } while ContinuousClock.now < deadline
        throw Failure(description: reason + (workspace.operationError.map { ": " + $0 } ?? ""))
    }
}

@main
struct LocalFileLinkReplay {
    @MainActor static func main() throws {
        try prepareIsolatedNativeReplay()
        NativeTypography.registerFonts()
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { await run(); app.terminate(nil) }
        app.run()
    }

    @MainActor private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: "evidence", withIntermediateDirectories: false)
            let replay = try await Replay(samples: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
            try await replay.run()
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
