import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Disabled editors can remain mounted. Withdraw the file type itself so
    /// AppKit does not advertise an import that the editor will refuse.
    public func nativeComposerFileDrop(enabled: Bool, isTargeted: Binding<Bool>? = nil,
                                       perform: @escaping @MainActor ([URL]) -> Void) -> some View {
        onDrop(of: enabled ? [.fileURL] : [], isTargeted: isTargeted) { providers in
            guard enabled, !providers.isEmpty else { return false }
            // Start every provider read inside the drop callback, while the
            // system still grants access to the drag's pasteboard.
            let reads = providers.map { provider in
                Task.immediate { await NativeComposerPaste.fileURL(provider) }
            }
            Task {
                var urls: [URL] = []
                for read in reads {
                    if let url = await read.value { urls.append(url) }
                }
                if !urls.isEmpty { perform(urls) }
            }
            return true
        }
    }
}
