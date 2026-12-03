import PackagePlugin
import Foundation

/// Build the macOS Metal library and native adaptive palette bundle.
@main
struct CloudMetalCompiler: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let palette = target.directoryURL.appending(path: "Resources/Palette.xcassets")
        try validatePalette(palette, sources: context.package.directoryURL.appending(path: "Sources"))
        let cache = context.pluginWorkDirectoryURL.appending(path: "ModuleCache-macosx")
        let generated = context.pluginWorkDirectoryURL.appending(path: "Palette-macosx")
        let contents = generated.appending(path: "PaletteResources-macosx.bundle/Contents")
        let resources = contents.appending(path: "Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "com.chief.ui.palette", "CFBundlePackageType": "BNDL",
                    "CFBundleVersion": "1", "CFBundleDevelopmentRegion": "en"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        let infoURL = contents.appending(path: "Info.plist")
        if (try? Data(contentsOf: infoURL)) != data { try data.write(to: infoURL) }
        let shaders = ["CloudLoading", "DispatchWave"].map { name in
            let source = target.directoryURL.appending(path: "Shaders/\(name).metal")
            let library = context.pluginWorkDirectoryURL.appending(path: "\(name)-macosx.metallib")
            return Command.buildCommand(
                displayName: "Compile macOS \(name) Metal shader",
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["-sdk", "macosx", "metal", "-std=metal3.0", "-mmacosx-version-min=26.0",
                            "-fmodules-cache-path=\(cache.path)", source.path, "-o", library.path],
                inputFiles: [source], outputFiles: [library]
            )
        }
        return shaders + [
            .prebuildCommand(
                displayName: "Compile adaptive SwiftUI palette",
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["-sdk", "macosx", "actool", palette.path, "--compile", resources.path,
                            "--platform", "macosx", "--minimum-deployment-target", "26.0"],
                outputFilesDirectory: generated
            )
        ]
    }

    private func validatePalette(_ palette: URL, sources: URL) throws {
        let pattern = try NSRegularExpression(pattern: #"\bpair\(\s*0x([0-9a-fA-F]+),\s*0x([0-9a-fA-F]+)"#)
        guard let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else { throw CocoaError(.fileReadNoSuchFile) }
        for case let file as URL in files {
            guard file.pathExtension == "swift" else { continue }
            let source = try String(contentsOf: file, encoding: .utf8) as NSString
            for match in pattern.matches(in: source as String, range: NSRange(location: 0, length: source.length)) {
                let light = UInt32(source.substring(with: match.range(at: 1)), radix: 16)!
                let dark = UInt32(source.substring(with: match.range(at: 2)), radix: 16)!
                let name = "palette-\(String(light, radix: 16))-\(String(dark, radix: 16)).colorset/Contents.json"
                guard FileManager.default.fileExists(atPath: palette.appending(path: name).path) else {
                    throw NSError(domain: "ChiefPalette", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing adaptive palette asset: \(name)"])
                }
            }
        }
    }
}
