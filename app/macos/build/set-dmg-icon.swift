import AppKit

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: set-dmg-icon <AppIcon.icns> <disk-image.dmg>\n", stderr)
    exit(2)
}

let iconPath = CommandLine.arguments[1]
let imagePath = CommandLine.arguments[2]
guard let icon = NSImage(contentsOfFile: iconPath),
      NSWorkspace.shared.setIcon(icon, forFile: imagePath, options: []) else {
    fputs("Could not set the Finder icon on \(imagePath) using \(iconPath)\n", stderr)
    exit(1)
}
