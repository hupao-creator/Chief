import AppKit
import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI
import WebKit

/// The warm, prebuilt Projections bundle served from the Chief plugin resource
/// bundle. Missing resources fail closed into the native read-only list.
enum NativeProjectionDiffResources {
    static let directoryName = "Projections"
    static let scheme = "chief-projections"
    static let host = "diff"
    static let hostIndexPath = "/index.html"
    static let rendererIndexPath = "/renderers/text-diff/index.html"
    static let catalogPath = "/renderers/index.json"
    static let inputPath = "/input.json"

    static let hostPolicy = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
        + "img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self'; frame-src 'self'; "
        + "worker-src 'self' blob:; object-src 'none'; base-uri 'none'; form-action 'none'"

    /// The renderer bundle's own policy, forwarded unchanged. It keeps the
    /// renderer sandboxed and blocks every network destination.
    static let rendererPolicy = "default-src 'none'; script-src 'unsafe-inline' 'wasm-unsafe-eval'; "
        + "style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; "
        + "worker-src blob:; connect-src 'none'; object-src 'none'; frame-src 'none'; "
        + "base-uri 'none'; form-action 'none'; sandbox allow-scripts"

    static var rootURL: URL? {
        NativeResources.bundle.resourceURL?.appendingPathComponent(directoryName, isDirectory: true)
    }

    static func documentURL(session: String, additionalQueryItems: [URLQueryItem] = []) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = hostIndexPath
        components.queryItems = [URLQueryItem(name: "session", value: session)] + additionalQueryItems
        return components.url!
    }

    /// Resolve a scheme request without allowing the URL to address anything
    /// outside the frozen bundle manifest. Query strings never select files.
    static func fileURL(for request: URL, root: URL) -> (url: URL, policy: String, mime: String)? {
        guard request.scheme == scheme, request.host == host,
              request.user == nil, request.password == nil, request.port == nil else { return nil }
        let path = request.path
        let relative: String
        let policy: String
        if path == hostIndexPath {
            relative = "index.html"; policy = hostPolicy
        } else if path == inputPath {
            relative = "input.json"; policy = hostPolicy
        } else if path == catalogPath {
            relative = "renderers/index.json"; policy = hostPolicy
        } else if path.hasPrefix("/assets/") {
            let name = String(path.dropFirst("/assets/".count))
            guard safeComponent(name) else { return nil }
            relative = "assets/\(name)"; policy = hostPolicy
        } else if path.hasPrefix("/renderers/text-diff/") {
            let name = String(path.dropFirst("/renderers/text-diff/".count))
            guard safeComponent(name) else { return nil }
            relative = "renderers/text-diff/\(name)"; policy = rendererPolicy
        } else {
            return nil
        }
        guard let mime = mimeType(for: relative) else { return nil }
        return (root.appendingPathComponent(relative, isDirectory: false), policy, mime)
    }

    static func mimeType(for relative: String) -> String? {
        switch (relative as NSString).pathExtension.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "json": "application/json; charset=utf-8"
        case "txt": "text/plain; charset=utf-8"
        default: nil
        }
    }

    private static func safeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\0")
    }

    static func isComplete(at root: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("assets").path,
                                             isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        let required = ["index.html", "renderers/index.json", "renderers/text-diff/index.html"]
        return required.allSatisfy {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
        }
    }
}

/// Only the first local document and the bundled renderer frame may navigate.
/// Remote links, downloads and new windows are cancelled; a refused navigation
/// leaves the already committed diff document in place.
enum NativeProjectionDiffNavigation {
    enum Decision: Equatable { case allow, cancel }

    static func decide(url: URL?, isMainFrame: Bool, targetIsNil: Bool,
                       shouldPerformDownload: Bool, method: String?, session: String) -> Decision {
        guard !targetIsNil, !shouldPerformDownload,
              (method ?? "GET").uppercased() == "GET",
              let url, url.scheme == NativeProjectionDiffResources.scheme,
              url.host == NativeProjectionDiffResources.host,
              url.user == nil, url.password == nil, url.port == nil else { return .cancel }
        if isMainFrame {
            guard url.path == NativeProjectionDiffResources.hostIndexPath,
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(
                      URLQueryItem(name: "session", value: session)) == true else { return .cancel }
        } else {
            guard url.path == NativeProjectionDiffResources.rendererIndexPath else { return .cancel }
        }
        return .allow
    }
}

/// The native message entry accepts only messages from the currently installed
/// web view's main frame carrying the live load's session token. Renderer
/// frames have no native bridge of their own.
enum NativeProjectionDiffBridge {
    static let handlerNames = ["spike", "projections"]

    static func accepts(isCurrentWebView: Bool, isMainFrame: Bool, name: String,
                        messageSession: String?, session: String) -> Bool {
        handlerNames.contains(name) && isCurrentWebView && isMainFrame && messageSession == session
    }
}

/// Read-only file facts accepted by the surface. `id` and `label` are the
/// frozen Projections identity: `<scope>:<path>` and `<scope> · <path>`.
public struct NativeProjectionDiffFile: Sendable, Equatable {
    public enum Scope: String, Sendable {
        case staged, unstaged, untracked, conflict

        init(rawValue: String) throws {
            switch rawValue {
            case "staged": self = .staged
            case "unstaged": self = .unstaged
            case "untracked": self = .untracked
            case "conflict", "conflicts": self = .conflict
            default: throw PluginContractError("Unknown Projections diff scope")
            }
        }
    }

    public let path: String
    public let scope: Scope
    public let status: String
    public let notice: String?
    public let oldPath: String?

    public var id: String { "\(scope.rawValue):\(path)" }
    public var label: String { "\(scope.rawValue) · \(path)" }

    public init(path: String, scope: Scope, status: String,
                notice: String? = nil, oldPath: String? = nil) {
        self.path = path; self.scope = scope; self.status = status
        self.notice = notice; self.oldPath = oldPath
    }

    init(json: JSONValue) throws {
        guard let object = json.objectValue,
              let path = object["path"]?.stringValue,
              let scope = object["scope"]?.stringValue,
              let status = object["status"]?.stringValue else {
            throw PluginContractError("Malformed Projections diff file")
        }
        self.path = try Self.validPath(path)
        self.scope = try Scope(rawValue: scope)
        self.status = try Self.validText(status, maximum: 64, field: "status")
        self.notice = try object["notice"].map { value in
            guard let text = value.stringValue else { throw PluginContractError("Invalid Projections diff notice") }
            return try Self.validText(text, maximum: 4096, field: "notice", allowEmpty: true)
        }
        self.oldPath = try object["oldPath"].map { value in
            guard let text = value.stringValue else { throw PluginContractError("Invalid Projections diff oldPath") }
            return try Self.validPath(text)
        }
        if let value = object["id"] {
            // The runtime's conflict scope is `conflicts`; the display model
            // uses `conflict`, so either spelling may accompany `scope:path`.
            let legacy = scope == "conflicts" ? "conflicts:\(path)" : nil
            guard let id = value.stringValue, id == self.id || id == legacy else {
                throw PluginContractError("Projections diff file id does not match scope:path")
            }
        }
        if let value = object["label"] {
            let legacy = scope == "conflicts" ? "conflicts · \(path)" : nil
            guard let label = value.stringValue, label == self.label || label == legacy else {
                throw PluginContractError("Projections diff file label does not match scope · path")
            }
        }
    }

    private static func validPath(_ value: String) throws -> String {
        let bytes = value.utf8
        guard !value.isEmpty, bytes.count <= 32_768, !bytes.contains(0),
              value.split(separator: "/", omittingEmptySubsequences: false)
                  .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw PluginContractError("Invalid Projections diff path")
        }
        return value
    }

    private static func validText(_ value: String, maximum: Int, field: String,
                                  allowEmpty: Bool = false) throws -> String {
        let bytes = value.utf8
        guard (allowEmpty || !value.isEmpty), bytes.count <= maximum, !bytes.contains(0) else {
            throw PluginContractError("Invalid Projections diff \(field)")
        }
        return value
    }

    /// Public construction stays convenient, while every surface input
    /// revalidates its files at the runtime-data boundary.
    func validate() throws {
        _ = try Self.validPath(path)
        _ = try Self.validText(status, maximum: 64, field: "status")
        if let notice { _ = try Self.validText(notice, maximum: 4096, field: "notice", allowEmpty: true) }
        if let oldPath { _ = try Self.validPath(oldPath) }
    }
}

/// A complete native comparison document set for the Projections host. The
/// surface serves it as same-origin `input.json`; no query or file I/O chooses
/// the data.
public struct NativeProjectionDiffInput: Sendable, Equatable {
    public let files: [NativeProjectionDiffFile]
    public let before: JSONValue
    public let after: JSONValue
    public let comparison: JSONValue

    public init(files: [NativeProjectionDiffFile], before: JSONValue,
                after: JSONValue, comparison: JSONValue) throws {
        guard before.objectValue != nil, after.objectValue != nil, comparison.objectValue != nil,
              comparison["changes"]?.isArray == true else {
            throw PluginContractError("Malformed Projections comparison documents")
        }
        for file in files { try file.validate() }
        self.files = files; self.before = before; self.after = after; self.comparison = comparison
    }

    public init(json: JSONValue) throws {
        guard let files = json["files"]?.arrayValue,
              let before = json["before"], let after = json["after"],
              let comparison = json["comparison"] else {
            throw PluginContractError("Malformed Projections diff input")
        }
        try self.init(files: files.map(NativeProjectionDiffFile.init(json:)),
                      before: before, after: after, comparison: comparison)
    }

    /// The host page fetches this document from the same custom-scheme origin,
    /// so it needs no CORS exception.
    func encodedInput() throws -> Data {
        var encodedFiles: [JSONValue] = []
        encodedFiles.reserveCapacity(files.count)
        for file in files {
            var object: [JSONText: JSONValue] = [
                JSONText("id"): .text(file.id),
                JSONText("label"): .text(file.label),
                JSONText("path"): .text(file.path),
                JSONText("scope"): .text(file.scope.rawValue),
                JSONText("status"): .text(file.status)
            ]
            if let notice = file.notice { object[JSONText("notice")] = .text(notice) }
            if let oldPath = file.oldPath { object[JSONText("oldPath")] = .text(oldPath) }
            encodedFiles.append(.object(object))
        }
        let projection: [JSONText: JSONValue] = [
            JSONText("id"): .text("git-diff"),
            JSONText("title"): .text("Git changes"),
            JSONText("renderer"): .text("text-diff")
        ]
        let object: [JSONText: JSONValue] = [
            JSONText("projection"): .object(projection),
            JSONText("files"): .array(encodedFiles),
            JSONText("before"): before,
            JSONText("after"): after,
            JSONText("comparison"): comparison
        ]
        return try JSONValue.object(object).encodedData()
    }
}

public enum NativeProjectionDiffFailure: Sendable, Equatable {
    case resourcesUnavailable
    case invalidInput
    case rendererFailed
    case timeout
    case processTerminated
    case loadFailed(String)
}

public enum NativeProjectionDiffStatus: Sendable, Equatable {
    case loading
    case painted
    case failed(NativeProjectionDiffFailure)
}

/// The Projections diff pane. Bundle scripts render the comparison; a failure
/// anywhere in loading, the renderer or WebKit falls back to the native
/// read-only file facts and Retry. It has no external network destination.
@MainActor
public struct NativeProjectionDiffSurface: View {
    public let input: NativeProjectionDiffInput
    public let theme: PluginTheme
    public let locale: JSONText
    public let onStatusChange: ((NativeProjectionDiffStatus) -> Void)?

    @State private var status: NativeProjectionDiffStatus = .loading
    @State private var retry = 0

    public init(input: NativeProjectionDiffInput, theme: PluginTheme,
                locale: JSONText = "zh-CN",
                onStatusChange: ((NativeProjectionDiffStatus) -> Void)? = nil) {
        self.input = input; self.theme = theme; self.locale = locale
        self.onStatusChange = onStatusChange
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            NativeAppKitPalette.thread.canvas.swiftUI
            NativeProjectionDiffWebView(input: input, theme: theme, locale: locale, retry: retry) { next in
                status = next
                onStatusChange?(next)
            }
            switch status {
            case .loading:
                NativeSurfaceLoading(english ? "Loading diff…" : "正在加载更改…")
            case .painted:
                EmptyView()
            case .failed(let failure):
                NativeProjectionDiffFallback(files: input.files, failure: failure,
                                             english: english, retry: retryNow)
            }
        }
        .clipped()
    }

    private var english: Bool { locale.string.hasPrefix("en") }

    private func retryNow() {
        status = .loading
        retry += 1
    }
}

private struct NativeProjectionDiffWebView: NSViewRepresentable {
    let input: NativeProjectionDiffInput
    let theme: PluginTheme
    let locale: JSONText
    let retry: Int
    let onStatus: (NativeProjectionDiffStatus) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(input: input, theme: theme, locale: locale, retry: retry, onStatus: onStatus)
    }

    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.update(input: input, theme: theme, locale: locale, retry: retry)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.dispose() }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        private var input: NativeProjectionDiffInput
        private var theme: PluginTheme
        private var locale: JSONText
        private var retry: Int
        private var onStatus: (NativeProjectionDiffStatus) -> Void
        private let scheme: NativeProjectionDiffScheme
        private var webView: WKWebView?
        private var controller: WKUserContentController?
        private var session = ""
        private var rendererReady = false
        private var painted = false
        private var paintedPublished = false
        private var failed = false
        private var disposed = false
        private var timeout: Task<Void, Never>?

        init(input: NativeProjectionDiffInput, theme: PluginTheme, locale: JSONText, retry: Int,
             onStatus: @escaping (NativeProjectionDiffStatus) -> Void) {
            self.input = input; self.theme = theme; self.locale = locale; self.retry = retry
            self.onStatus = onStatus
            scheme = NativeProjectionDiffScheme()
        }

        func makeView() -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
            configuration.setURLSchemeHandler(scheme, forURLScheme: NativeProjectionDiffResources.scheme)
            let controller = configuration.userContentController
            controller.addUserScript(Self.themeScript(dark: theme == .dark))
            controller.addUserScript(NativeWebScrollbarStyle.projectionsScript)
            for name in NativeProjectionDiffBridge.handlerNames {
                controller.add(self, name: name)
            }
            self.controller = controller
            let view = WKWebView(frame: .zero, configuration: configuration)
            view.navigationDelegate = self
            view.uiDelegate = self
            view.allowsMagnification = false
            view.applyAppearance(theme)
            view.setAccessibilityLabel(locale.string.hasPrefix("en") ? "Git changes diff" : "Git 更改")
            webView = view
            load()
            return view
        }

        func update(input: NativeProjectionDiffInput, theme: PluginTheme, locale: JSONText, retry: Int) {
            guard !disposed else { return }
            let changedInput = input != self.input
            let changedTheme = theme != self.theme
            let changedLocale = locale != self.locale
            let retryRequested = retry != self.retry
            self.input = input; self.theme = theme; self.locale = locale; self.retry = retry
            if changedLocale {
                webView?.setAccessibilityLabel(locale.string.hasPrefix("en") ? "Git changes diff" : "Git 更改")
            }
            if changedInput || retryRequested {
                load()
            } else if changedTheme {
                webView?.applyAppearance(theme)
                let dark = theme == .dark ? "true" : "false"
                webView?.evaluateJavaScript("globalThis.__chiefProjectionsSetTheme?.(\(dark));")
            }
        }

        private func load() {
            guard let view = webView else { return }
            timeout?.cancel(); timeout = nil
            failed = false; rendererReady = false; painted = false; paintedPublished = false
            publish(.loading)
            guard let root = NativeProjectionDiffResources.rootURL,
                  NativeProjectionDiffResources.isComplete(at: root) else {
                fail(.resourcesUnavailable); return
            }
            let data: Data
            do { data = try input.encodedInput() }
            catch { fail(.invalidInput); return }
            session = UUID().uuidString
            scheme.configure(root: root, input: data)
            view.stopLoading()
            let request = URLRequest(url: NativeProjectionDiffResources.documentURL(session: session),
                                     cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            view.load(request)
            startTimeout()
        }

        private func startTimeout() {
            timeout?.cancel()
            timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self, !self.painted, !self.failed else { return }
                self.fail(.timeout)
            }
        }

        private func publish(_ status: NativeProjectionDiffStatus) {
            guard !disposed else { return }
            // Coordinator work begins inside a SwiftUI update; publish state on
            // the next main-queue turn so the view is not mutated mid-update.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.disposed else { return }
                self.onStatus(status)
            }
        }

        private func fail(_ failure: NativeProjectionDiffFailure) {
            guard !disposed, !failed else { return }
            failed = true; painted = false; rendererReady = false
            timeout?.cancel(); timeout = nil
            publish(.failed(failure))
        }

        private func checkPainted() {
            guard !disposed, !failed, !paintedPublished, rendererReady, painted else { return }
            paintedPublished = true
            timeout?.cancel(); timeout = nil
            publish(.painted)
        }

        func dispose() {
            guard !disposed else { return }
            disposed = true
            timeout?.cancel(); timeout = nil
            webView?.navigationDelegate = nil; webView?.uiDelegate = nil
            webView?.stopLoading()
            if let controller {
                for name in NativeProjectionDiffBridge.handlerNames {
                    controller.removeScriptMessageHandler(forName: name)
                }
                controller.removeAllUserScripts()
            }
            scheme.reset()
            webView = nil; controller = nil
            onStatus = { _ in }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard !disposed, webView === self.webView, !failed else { decisionHandler(.cancel); return }
            let decision = NativeProjectionDiffNavigation.decide(
                url: action.request.url, isMainFrame: action.targetFrame?.isMainFrame ?? false,
                targetIsNil: action.targetFrame == nil, shouldPerformDownload: action.shouldPerformDownload,
                method: action.request.httpMethod, session: session)
            decisionHandler(decision == .allow ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(webView, error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(webView, error)
        }

        private func failed(_ view: WKWebView, _ error: Error) {
            guard !disposed, view === webView, !failed else { return }
            let error = error as NSError
            // A refused remote/subframe navigation cancels only that request.
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled ||
                error.domain == "WebKitErrorDomain" && error.code == 102 { return }
            fail(.loadFailed(error.localizedDescription))
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard !disposed, webView === self.webView else { return }
            fail(.processTerminated)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !disposed, !failed, let view = message.webView, view === webView,
                  NativeProjectionDiffBridge.accepts(
                      isCurrentWebView: true, isMainFrame: message.frameInfo.isMainFrame,
                      name: message.name,
                      messageSession: (message.body as? [String: Any])?["session"] as? String,
                      session: session),
                  let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "renderer-status":
                guard let value = body["status"] as? String else { return }
                if value == "ready" {
                    rendererReady = true; checkPainted()
                } else if value == "failed" || value == "error" {
                    fail(.rendererFailed)
                } else if !painted {
                    rendererReady = false
                }
            case "painted":
                guard body["painted"] != nil else { return }
                painted = true; checkPainted()
            case "input-error", "catalog-error":
                fail(.rendererFailed)
            case "ready", "boot", "script-booted", "input-loaded", "catalog-loaded", "selection":
                break
            default:
                break
            }
        }

        /// `auto` color mode in the vendored host follows
        /// `prefers-color-scheme`. Override that one query so the pane follows
        /// the app's explicit light/dark choice rather than the window's
        /// inferred appearance, and expose a setter for live theme changes.
        private static func themeScript(dark: Bool) -> WKUserScript {
            let initial = dark ? "true" : "false"
            let source = """
            (() => {
              const query = '(prefers-color-scheme: dark)';
              const original = window.matchMedia.bind(window);
              const listeners = new Set();
              let dark = \(initial);
              const apply = () => {
                if (document.documentElement) document.documentElement.style.colorScheme = dark ? 'dark' : 'light';
                for (const listener of listeners) listener({matches: dark, media: query});
              };
              window.matchMedia = value => {
                if (value !== query) return original(value);
                return {
                  media: query,
                  get matches() { return dark; },
                  onchange: null,
                  addEventListener(type, listener) { if (type === 'change') listeners.add(listener); },
                  removeEventListener(type, listener) { if (type === 'change') listeners.delete(listener); },
                  addListener(listener) { listeners.add(listener); },
                  removeListener(listener) { listeners.delete(listener); },
                  dispatchEvent() { return false; }
                };
              };
              globalThis.__chiefProjectionsSetTheme = next => {
                if (dark === next) return;
                dark = next; apply();
              };
              if (document.documentElement) apply();
              else document.addEventListener('DOMContentLoaded', apply, {once: true});
            })();
            """
            return WKUserScript(source: source, injectionTime: .atDocumentStart,
                                forMainFrameOnly: true, in: .page)
        }
    }
}

@MainActor
private final class NativeProjectionDiffScheme: NSObject, WKURLSchemeHandler {
    private var root: URL?
    private var input: Data?

    func configure(root: URL, input: Data) {
        self.root = root; self.input = input
    }

    func reset() {
        root = nil; input = nil
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let request = urlSchemeTask.request.url, let root,
              (urlSchemeTask.request.httpMethod ?? "GET").uppercased() == "GET" else {
            urlSchemeTask.didFailWithError(URLError(.resourceUnavailable)); return
        }
        guard let resolved = NativeProjectionDiffResources.fileURL(for: request, root: root) else {
            // Missing or unlisted resources never produce a document. There is
            // no executable 404 page whose scripts could outlive CSP.
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let data: Data
        if request.path == NativeProjectionDiffResources.inputPath {
            guard let input else { urlSchemeTask.didFailWithError(URLError(.resourceUnavailable)); return }
            data = input
        } else {
            do { data = try Data(contentsOf: resolved.url, options: .mappedIfSafe) }
            catch { urlSchemeTask.didFailWithError(error); return }
        }
        guard let response = HTTPURLResponse(
            url: request, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": resolved.mime,
                "Content-Length": String(data.count),
                "Content-Security-Policy": resolved.policy,
                "Cache-Control": "no-store",
                "X-Content-Type-Options": "nosniff"
            ]) else {
            urlSchemeTask.didFailWithError(URLError(.badServerResponse)); return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

@MainActor
private struct NativeProjectionDiffFallback: View {
    let files: [NativeProjectionDiffFile]
    let failure: NativeProjectionDiffFailure
    let english: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                NativeIcon(name: "CircleAlert", size: 18)
                Text(english ? "Interactive diff view unavailable" : "交互式更改视图不可用")
                    .font(.system(size: 13, weight: .semibold))
            }
            Text(reason)
                .font(.caption)
                .foregroundStyle(NativeAppKitPalette.thread.muted.swiftUI)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if files.isEmpty {
                        Text(english ? "No changed files were reported." : "没有报告更改的文件。")
                            .font(.caption)
                            .foregroundStyle(NativeAppKitPalette.thread.muted.swiftUI)
                    }
                    ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                        row(file)
                    }
                }
            }
            HStack {
                Spacer()
                Button(english ? "Retry" : "重试", action: retry)
                    .buttonStyle(.bordered)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(NativeAppKitPalette.thread.canvas.swiftUI)
        .accessibilityElement(children: .contain)
    }

    private var reason: String {
        switch failure {
        case .resourcesUnavailable:
            english ? "The bundled diff renderer is missing." : "内置更改渲染器缺失。"
        case .invalidInput:
            english ? "The diff data is malformed." : "更改数据格式无效。"
        case .rendererFailed:
            english ? "The diff renderer stopped." : "更改渲染器已停止。"
        case .timeout:
            english ? "The diff renderer did not become ready within 10 seconds."
                : "更改渲染器未在 10 秒内就绪。"
        case .processTerminated:
            english ? "The web content process exited." : "网页内容进程已退出。"
        case .loadFailed(let message):
            english ? "The diff document could not load. \(message)"
                : "无法加载更改文档。\(message)"
        }
    }

    private func row(_ file: NativeProjectionDiffFile) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(file.scope.rawValue)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(NativeAppKitPalette.thread.muted.swiftUI)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(NativeAppKitPalette.thread.lineSoft.swiftUI, in: Capsule())
                Text(file.path)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                Text(file.status)
                    .font(.system(size: 10))
                    .foregroundStyle(NativeAppKitPalette.thread.muted.swiftUI)
            }
            if let oldPath = file.oldPath {
                Text(english ? "from \(oldPath)" : "来自 \(oldPath)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(NativeAppKitPalette.thread.muted.swiftUI)
            }
            if let notice = file.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(NativeAppKitPalette.thread.muted.swiftUI)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(file.label), \(file.status)\(file.notice.map { ", \($0)" } ?? "")")
    }
}

@MainActor
private extension WKWebView {
    func applyAppearance(_ theme: PluginTheme) {
        appearance = NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
    }
}
