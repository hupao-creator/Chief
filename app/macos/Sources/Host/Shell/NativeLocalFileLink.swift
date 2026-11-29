import AppKit
import ChiefPluginAPI
import Darwin

@MainActor
enum NativeLocalFileLink {
    typealias SystemOpen = @MainActor (URL, NSWorkspace.OpenConfiguration) async throws -> Void

    static func systemOpen(_ url: URL, configuration: NSWorkspace.OpenConfiguration) async throws {
        _ = try await NSWorkspace.shared.open(url, configuration: configuration)
    }

    static func open(_ url: URL, locale: DesktopLocale, using openInSystem: SystemOpen) async throws {
        try Task.checkCancellation()
        let path = URL(fileURLWithPath: url.path)
        try checkAccess(path, locale: locale)
        let isHTML = ["html", "htm"].contains(path.pathExtension.lowercased())
        let target: URL
        if isHTML {
            // The system fallback obeys the same document boundary as the Browser Sidecard.
            guard let document = ClientLocalHTMLDocument(url.absoluteString) else {
                throw PluginContractError(locale.text("此链接必须指向本机可读取的 HTML 文件。请检查路径。",
                    "This link must point to a readable HTML file on your Mac. Check the path."))
            }
            target = document.url
        } else {
            target = url
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.promptsUserIfNeeded = false
        do {
            try await openInSystem(target, configuration)
        } catch {
            try Task.checkCancellation()
            // The target may have moved or become inaccessible during the system handoff.
            try checkAccess(path, locale: locale)
            NSWorkspace.shared.activateFileViewerSelecting([path])
        }
    }

    private static func checkAccess(_ url: URL, locale: DesktopLocale) throws {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw accessFailure(errno, locale: locale) }
        let kind = info.st_mode & mode_t(S_IFMT)
        guard kind == mode_t(S_IFREG) || kind == mode_t(S_IFDIR) else {
            throw PluginContractError(locale.text("此链接指向无法作为文件或文件夹打开的项目。请获取新的链接。",
                "This link points to an item that can’t be opened as a file or folder. Get a new link."))
        }
        let isDirectory = kind == mode_t(S_IFDIR)
        guard access(url.path, isDirectory ? R_OK | X_OK : R_OK) == 0 else {
            throw accessFailure(errno, locale: locale)
        }
    }

    private static func accessFailure(_ code: Int32, locale: DesktopLocale) -> PluginContractError {
        let message: String
        switch code {
        case ENOENT, ENOTDIR:
            message = locale.text("找不到链接中的文件或文件夹。请确认它是否已移动，或获取新的链接。",
                "The linked file or folder couldn’t be found. Check whether it moved or get a new link.")
        case EACCES, EPERM:
            message = locale.text("Chief 没有权限读取此文件或文件夹。请检查访问权限后重试。",
                "Chief doesn’t have permission to read this file or folder. Check its access permissions and try again.")
        default:
            message = locale.text("Chief 无法访问此文件或文件夹。请检查路径和所在磁盘后重试。",
                "Chief couldn’t access this file or folder. Check the path and its drive, then try again.")
        }
        return PluginContractError(message)
    }
}
