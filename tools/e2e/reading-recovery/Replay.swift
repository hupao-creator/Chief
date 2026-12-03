import AppKit
import ChiefPluginUI

@main struct ReadingRecoveryReplay {
    @MainActor static func main() throws {
        try prepareIsolatedNativeReplay()
        NativeTypography.registerFonts()
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task {
            do {
                let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                try await replayBrowser(in: root)
                print("Reading recovery replay passed")
                application.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                exit(1)
            }
        }
        application.run()
    }
}
