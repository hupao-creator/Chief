import ChiefSidecardBrowser
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

extension EnvironmentValues {
    @Entry public var nativeApplicationReadingPanel = false
    @Entry var nativeApplicationOpenLinkCard: ((URL) -> Void)?
    @Entry var nativeApplicationCloseLinkCard: (() -> Bool)?
    @Entry public var nativeReportExecutionInputChanged: ((ApplicationExecutionRef?, Bool, (() -> Void)?) -> Void)?
}

public struct NativeApplicationReadingPanel: ViewModifier {
    let enabled: Bool
    var suppressed = false
    var returnsToCollection = false
    var dismissToOverview: (() -> Void)?
    let onClose: () -> Void
    @Environment(\.locale) private var locale

    public init(enabled: Bool, suppressed: Bool = false, returnsToCollection: Bool = false,
                dismissToOverview: (() -> Void)? = nil, onClose: @escaping () -> Void) {
        self.enabled = enabled
        self.suppressed = suppressed
        self.returnsToCollection = returnsToCollection
        self.dismissToOverview = dismissToOverview
        self.onClose = onClose
    }

    public func body(content: Content) -> some View {
        if enabled {
            let chinese = locale.language.languageCode?.identifier == "zh"
            let isBack = dismissToOverview == nil && returnsToCollection
            let label = dismissToOverview != nil ? (chinese ? "返回俯瞰" : "Back to overview")
                : returnsToCollection ? (chinese ? "返回 Super Thread 合集" : "Back to Super Thread Collection")
                : (chinese ? "关闭 Super Thread" : "Close Super Thread")
            NativeReportLinkWorkspace(suppressed: suppressed, onClose: onClose) {
                content
                    .nativeReadingPanelClose(label: label, identifier: isBack ? "reading-panel-back" : "reading-panel-close",
                        overlaysContent: true, isBack: isBack, onClose: dismissToOverview ?? onClose)
                    .background(NativeReadingPanelFrame(identifier: "report-reading-panel"))
                    .accessibilityIdentifier("report-reading-panel")
            }
        } else { content }
    }
}

private struct NativeReportLinkWorkspace<Content: View>: View {
    let suppressed: Bool
    let onClose: () -> Void
    @ViewBuilder var content: Content
    @State private var auxiliaryBack: NativeReadingAuxiliaryBackAction?
    @State private var requestID = UUID()
    @State private var url: URL?
    @State private var localSidecards = NativeReportSidecardPresentation()
    @Environment(\.nativeReportSidecards) private var sharedSidecards
    private var sidecards: NativeReportSidecardPresentation { sharedSidecards ?? localSidecards }
    @State private var retainedWidth: CGFloat?
    @State private var dragging = false
    @State private var dividerEdge = NativeSidecardDividerEdge()
    @State private var executionInput: NativeReportExecutionInput?
    @Environment(\.nativeExecutionDockPlacement) private var executionPlacement
    @Environment(\.nativeReportPanelReturn) private var returning
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.nativeReportExecutionInputChanged) private var inputChanged
    @Environment(\.locale) private var locale
    private var expanded: Bool { sidecards.active == .browser }

    var body: some View {
        GeometryReader { geometry in
            let size = CGSize(width: max(1, geometry.size.width - 76), height: geometry.size.height)
            let layout = NativeSidecardWorkspaceGeometry(size: size, open: expanded,
                preferredWidth: 0.5, retainedWidth: retainedWidth)
            let browserLauncher = CGPoint(x: size.width + 38, y: size.height / 2 + 28)
            ZStack(alignment: .topLeading) {
                content
                    .environment(\.nativeReportSidecards, sidecards)
                    .environment(\.nativeApplicationOpenLinkCard, { target in
                        guard !suppressed else { return }
                        url = target; requestID = UUID(); sidecards.open(.browser)
                    })
                    .environment(\.nativeApplicationCloseLinkCard, {
                        if returning != nil { return true }
                        if sidecards.active == .browser || sidecards.pending == .browser { sidecards.close(); return true }
                        if let auxiliaryBack { auxiliaryBack.perform(); return true }
                        return false
                    })
                    .environment(\.nativeReadingAuxiliarySuppressed, suppressed)
                    .environment(\.nativeReadingAuxiliaryLauncherPosition,
                        CGPoint(x: size.width + 38, y: size.height / 2 - (url == nil ? 0 : 28)))
                    // Give the nested Report its final proposal in this same update.
                    // The document owns one viewport travel across both Sidecard types.
                    .environment(\.nativeReportLayoutSizes,
                        (content: CGSize(width: layout.mainWidth, height: layout.mainHeight), workspace: size))
                    .frame(width: layout.mainWidth, height: layout.mainHeight)
                // Keep the shell mounted before the first HTML link arrives,
                // so selection animates its existing launcher-sized aperture in
                // the same transaction as every other sidecard and main pane.
                ZStack(alignment: .topLeading) {
                    if let url {
                        let browserRequest = requestID
                        let selectionID = sidecards.selectionID
                        NativeBrowserDocumentCard(url: url, requestID: requestID, suppressed: suppressed || !expanded,
                            onClose: {
                                guard browserRequest == requestID, selectionID == sidecards.selectionID,
                                      sidecards.active == .browser else { return }
                                sidecards.close()
                            })
                    } else { Color.clear }
                }
                .environment(\.nativeReadingNavigation, nil)
                .clipShape(RoundedRectangle(cornerRadius: 21))
                .modifier(NativeSidecardFold(progress: expanded ? 1 : 0,
                    source: CGRect(x: browserLauncher.x - 21, y: browserLauncher.y - 21, width: 42, height: 42),
                    destination: CGRect(x: layout.surfaceX, y: layout.surfaceY,
                        width: layout.surfaceWidth, height: layout.surfaceHeight),
                    frameIdentifier: "report-link-card", fadesOnClose: true, reportReturn: true,
                    animated: scenePhase == .active && !dragging && !suppressed, selection: sidecards.column))
                .allowsHitTesting(expanded && !suppressed)
                .disabled(!expanded || suppressed)
                .accessibilityHidden(!expanded || suppressed)
                .accessibilityIdentifier("report-link-card")
                NativeSidecardDivider(width: layout.cardWidth, maximumWidth: layout.maximumCardWidth,
                    edge: dividerEdge, active: url != nil && expanded && !layout.stacked
                        && returning == nil && !suppressed && scenePhase == .active,
                    onWidthChange: { retainedWidth = $0 }, onDraggingChange: { dragging = $0 })
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                if url != nil {
                    NativeSidecardToggle(expanded: expanded || sidecards.pending == .browser,
                        label: locale.language.languageCode?.identifier == "zh" ? "网页" : "Browser",
                        action: { sidecards.toggle(.browser) }) {
                        NativeIcon(name: "Globe2", size: 17, strokeWidth: 1.8)
                            .frame(width: 42, height: 42).contentShape(Circle())
                    }
                    .position(browserLauncher)
                    .disabled(suppressed || returning != nil)
                    .opacity(returning == nil ? 1 : 0)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .overlayPreferenceValue(NativeReadingAuxiliaryToolbarKey.self) { toolbar in
                toolbar
                    .position(x: size.width + 38, y: size.height / 2 - (url == nil ? 0 : 28))
                    .disabled(suppressed || returning != nil)
                    .opacity(returning == nil ? 1 : 0)
            }
        }
        .environment(\.nativeSidecardDividerEdge, dividerEdge)
        .background(alignment: .topLeading) {
            NativeExecutionDockRegion(placement: executionPlacement,
                active: executionInput != nil && !suppressed,
                onSettled: { inputChanged?(executionInput?.reference, executionInput?.ready == true, returnFromExecution) })
                .destinationFrame(executionInput?.frame)
                .allowsHitTesting(false)
        }
        .onPreferenceChange(NativeReportExecutionInputKey.self) { next in
            let sameColumn = next != nil && executionInput?.frame == next?.frame
            executionInput = next
            // A new column waits for native travel. At the same column the
            // existing marker publishes each reader's input as it becomes ready.
            if !sameColumn { inputChanged?(next?.reference, false, returnFromExecution) }
        }
        .nativeVimCommands(.source, active: !suppressed && returning == nil) { command in
            guard case .back = command, let auxiliaryBack else { return false }
            auxiliaryBack.perform()
            return true
        }
        .onPreferenceChange(NativeReadingAuxiliaryBackKey.self) { auxiliaryBack = $0 }
        .onChange(of: suppressed) { _, hidden in
            if hidden { sidecards.updateLayout(ready: false, suppressed: true, retainingForReturn: returning != nil) }
        }
        .onDisappear { sidecards.cancel(); auxiliaryBack = nil; inputChanged?(nil, false, nil) }
        .nativeReadingEscape(perform: suppressed || returning != nil ? nil : {
            if sidecards.active == .browser || sidecards.pending == .browser { sidecards.close() }
            else if let auxiliaryBack { auxiliaryBack.perform() }
            else { onClose() }
        })
    }

    private func returnFromExecution() {
        if let auxiliaryBack { auxiliaryBack.perform() }
        else { sidecards.close() }
    }
}
