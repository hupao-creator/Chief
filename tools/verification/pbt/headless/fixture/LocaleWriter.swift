import ChiefCore
import Foundation

@main private enum LocaleWriter {
    static func main() throws {
        let data = URL(fileURLWithPath: CommandLine.arguments[1])
        let profile = try RuntimeProfile(dataDirectory: data, homeDirectory: data.deletingLastPathComponent())
        try profile.writeOutputLocale(CommandLine.arguments[2])
    }
}
