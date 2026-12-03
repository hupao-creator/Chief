import AppKit
import QuartzCore
import SpriteKit
import SwiftUI
import ChiefPluginAPI

struct NativeOnboardingTagAnimation: View {
    let harnesses: [AnyHarnessPlugin]
    let locale: DesktopLocale
    var visitPlaybackStarted: Binding<Bool>? = nil
    private struct Playback: Equatable {
        let size: CGSize
        let dark: Bool
        let active: Bool
        let locale: DesktopLocale
        let harnesses: [String]
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var windowVisible = true
    @State private var viewport = CGSize(width: 560, height: 250)
    @State private var scene = NativeOnboardingTagScene()
    @State private var playbackStarted = false
    private var started: Bool {
        get { visitPlaybackStarted?.wrappedValue ?? playbackStarted }
        nonmutating set {
            if let visitPlaybackStarted { visitPlaybackStarted.wrappedValue = newValue }
            else { playbackStarted = newValue }
        }
    }
    private var active: Bool { windowVisible && scenePhase == .active }

    var body: some View {
        if !harnesses.isEmpty { animation }
    }

    private var animation: some View {
        NativeOnboardingTagSurface(scene: scene)
            .frame(height: 250)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(locale.text("分散的会话被标签归类，便于找到所需内容", "Scattered conversations organize into tags, making them easier to find"))
            .accessibilityIdentifier("tag-capability-animation")
            .background(NativeSettingsWindowVisibility { windowVisible = $0 })
            .task(id: Playback(size: viewport, dark: colorScheme == .dark, active: active, locale: locale, harnesses: harnesses.map { $0.descriptor.id.string })) {
                scene.prepare(size: viewport, dark: colorScheme == .dark, harnesses: harnesses, locale: locale)
                guard NativeCapabilityPlayback.shouldPlay(active: active,
                                                           started: Binding(get: { started }, set: { started = $0 })) else {
                    scene.organize(animated: false)
                    return
                }
                do {
                    // Initial layout may resize the scene before any tokens arrive.
                    // Once playback starts, task restarts only rebuild the final frame.
                    try await Task.sleep(for: .milliseconds(250))
                    NativeCapabilityPlayback.begin(Binding(get: { started }, set: { started = $0 }))
                    for arrival in NativeOnboardingTagScene.arrivals {
                        scene.drop(arrival.index)
                        try await Task.sleep(for: .milliseconds(arrival.pause))
                    }
                    try await Task.sleep(for: .milliseconds(2400))
                    scene.organize(animated: true)
                } catch { return }
            }
            .onDisappear { scene.stop() }
    }
}

/// The transparent physics renderer and the grouped layer tree share unflipped scene coordinates.
@MainActor private struct NativeOnboardingTagSurface: NSViewRepresentable {
    let scene: NativeOnboardingTagScene

    func makeNSView(context: Context) -> Canvas { Canvas(frame: .zero) }
    func updateNSView(_ view: Canvas, context: Context) { view.install(scene) }
    static func dismantleNSView(_ view: Canvas, coordinator: ()) { view.install(nil) }

    final class TransparentView: SKView {
        override var isOpaque: Bool { false }
    }

    final class Canvas: NSView {
        private let physics = TransparentView(frame: .zero)
        private let grouping = NSView(frame: .zero)
        private var scene: NativeOnboardingTagScene?

        override init(frame: NSRect) {
            super.init(frame: frame)
            physics.allowsTransparency = true
            for child in [physics as NSView, grouping] {
                child.wantsLayer = true
                child.layer?.isOpaque = false
                child.layer?.backgroundColor = NSColor.clear.cgColor
                addSubview(child)
            }
        }
        required init?(coder: NSCoder) { nil }

        func install(_ next: NativeOnboardingTagScene?) {
            guard scene !== next else { return }
            scene?.groupedPlane.removeFromSuperlayer()
            scene = next
            physics.presentScene(next)
            physics.isPaused = next?.groupedPlane.isHidden != true
            physics.isHidden = physics.isPaused
            if let next { grouping.layer?.addSublayer(next.groupedPlane) }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            physics.frame = bounds
            grouping.frame = bounds
            scene?.groupedPlane.frame = grouping.bounds
            CATransaction.commit()
        }
    }
}

@MainActor private final class NativeOnboardingTagScene: SKScene {
    let groupedPlane = CALayer()
    private let categories: [(String, Color)] = [
        ("设计", .purple), ("开发", .blue), ("调研", .orange), ("文档", .teal), ("维护", .green)
    ]
    private var tasks: [(String, Int, Int)] {
        let openCode = harnesses.firstIndex { $0.descriptor.id.string == "opencode" }
        return [
            (locale.text("设计登录页面", "Refine login UI"), 0, 0), (locale.text("优化搜索体验", "Improve search"), 1, openCode ?? 1), (locale.text("整理用户访谈", "Review interviews"), 2, 2),
            (locale.text("补充使用指南", "Write user guide"), 3, 1), (locale.text("执行回归检查", "Run regression"), 4, 0), (locale.text("调整窗口布局", "Arrange windows"), 0, 2),
            (locale.text("接入模型接口", "Connect models"), 1, 0), (locale.text("分析竞品体验", "Compare products"), 2, 1), (locale.text("更新开发文档", "Update dev docs"), 3, openCode ?? 2),
            (locale.text("修复会话恢复", "Restore sessions"), 4, 1), (locale.text("打磨标签样式", "Polish tag style"), 0, 0), (locale.text("完善搜索结果", "Refine search results"), 1, 2),
            (locale.text("调研快捷操作", "Explore shortcuts"), 2, openCode ?? 0), (locale.text("整理版本说明", "Write release notes"), 3, 1), (locale.text("排查窗口焦点", "Fix window focus"), 4, 2)
        ]
    }
    static let arrivals: [(index: Int, pause: Int)] = [
        (5, 90), (1, 230), (11, 75), (3, 110), (8, 320),
        (0, 65), (13, 170), (6, 90), (4, 260), (10, 80),
        (7, 140), (14, 65), (2, 210), (12, 110), (9, 180)
    ]
    private var harnesses: [AnyHarnessPlugin] = []
    private var locale = DesktopLocale.chinese
    private let content = SKNode()
    private var tokens: [Int: SKSpriteNode] = [:]
    private var labels: [CGImage] = []
    private var textures: [SKTexture] = []
    private var groupedImages: [CGImage] = []
    private var tokenSize = CGSize(width: 106, height: 34)

    override init() {
        super.init(size: .init(width: 560, height: 250))
        scaleMode = .resizeFill
        backgroundColor = .clear
        groupedPlane.isHidden = true
        groupedPlane.masksToBounds = true
        physicsWorld.gravity = .init(dx: 0, dy: -7.8)
    }
    required init?(coder: NSCoder) { fatalError("Onboarding scene is created in code") }

    func prepare(size: CGSize, dark: Bool, harnesses: [AnyHarnessPlugin], locale: DesktopLocale) {
        stop()
        self.harnesses = harnesses; self.locale = locale
        guard size.width > 40, size.height > 0 else { return }
        self.size = size
        tokenSize.width = min(106, size.width / 5 - 6)
        // The walls extend above the visible scene so entries can fall through its top.
        // Only the physics body exists: no container surface or outline is rendered.
        physicsBody = SKPhysicsBody(edgeLoopFrom: .init(x: 8, y: 12, width: size.width - 16, height: size.height + 260))
        physicsBody?.friction = 0.7
        physicsBody?.restitution = 0.22
        let scheme: ColorScheme = dark ? .dark : .light
        textures = tasks.map { task in
            SKTexture(cgImage: image(tokenLabel(task, grouped: false, dark: dark).environment(\.colorScheme, scheme)))
        }
        groupedImages = tasks.map { task in
            image(tokenLabel(task, grouped: true, dark: dark).environment(\.colorScheme, scheme))
        }
        labels = categories.enumerated().map { index, category in
            let label = VStack(spacing: 10) {
                Text(locale.text(category.0, ["Design", "Build", "Research", "Docs", "Upkeep"][index])).font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(category.1.opacity(dark ? 0.18 : 0.09), in: Capsule())
                Capsule().fill(category.1.opacity(0.25)).frame(width: 1, height: 12)
            }.environment(\.colorScheme, scheme)
            return image(label)
        }
        if content.parent == nil { addChild(content) }
        view?.isHidden = false
        view?.isPaused = false
    }

    func drop(_ index: Int) {
        guard textures.indices.contains(index) else { return }
        let node = makeToken(index)
        let fractions: [CGFloat] = [0.28, 0.64, 0.40, 0.75, 0.22, 0.57, 0.46, 0.82, 0.33, 0.70, 0.18, 0.52, 0.62, 0.38, 0.79]
        let margin = tokenSize.width / 2 + 12
        node.position = .init(x: margin + fractions[index] * (size.width - 2 * margin), y: size.height + 28)
        node.zRotation = CGFloat(index * 13 % 19 - 9) * 0.025
        let body = SKPhysicsBody(rectangleOf: tokenSize)
        body.mass = 0.2
        body.friction = 0.65
        body.restitution = 0.3
        body.linearDamping = 0.5
        body.angularDamping = 1.8
        body.velocity = .init(dx: CGFloat(index * 37 % 161 - 80), dy: -45)
        body.angularVelocity = CGFloat(index * 11 % 17 - 8) * 0.14
        body.usesPreciseCollisionDetection = true
        node.physicsBody = body
    }

    func organize(animated: Bool) {
        guard groupedImages.count == tasks.count else { return }
        // The solver's last poses are the presentation starts. No physics step or
        // asynchronous frame submission can race the handoff to the grouped tree.
        view?.isPaused = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        groupedPlane.sublayers = nil
        let start = groupedPlane.convertTime(CACurrentMediaTime(), from: nil)
        for (index, image) in labels.enumerated() {
            let point = CGPoint(x: size.width / 5 * (CGFloat(index) + 0.5), y: size.height - 32)
            let layer = groupedLayer(image, size: CGSize(width: CGFloat(image.width) / 2,
                                                         height: CGFloat(image.height) / 2), at: point)
            if animated {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.3
                fade.beginTime = start
                fade.timingFunction = CAMediaTimingFunction(name: .linear)
                layer.add(fade, forKey: "tag.label")
            }
        }
        let entries = tasks
        // Keep the collision renderer's insertion order while the cards cross.
        for arrival in Self.arrivals {
            let index = arrival.index
            let category = entries[index].1
            let row = entries[..<index].filter { $0.1 == category }.count
            let destination = CGPoint(x: size.width / 5 * (CGFloat(category) + 0.5), y: size.height - 101 - CGFloat(row) * 48)
            let layer = groupedLayer(groupedImages[index], size: tokenSize, at: destination)
            guard animated, let node = tokens[index] else { continue }
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = node.position
            move.toValue = destination
            move.duration = 0.95
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = atan2(sin(node.zRotation), cos(node.zRotation))
            turn.toValue = 0
            turn.duration = 0.75
            let travel = CAAnimationGroup()
            travel.animations = [move, turn]
            travel.duration = move.duration
            travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            travel.beginTime = start + Double(index) * 0.035
            travel.fillMode = .backwards
            layer.add(travel, forKey: "tag.organize")
        }
        groupedPlane.isHidden = false
        view?.isHidden = true
        content.removeAllChildren()
        tokens.removeAll()
        CATransaction.commit()
    }

    private func groupedLayer(_ image: CGImage, size: CGSize, at position: CGPoint) -> CALayer {
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = 2
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.position = position
        groupedPlane.addSublayer(layer)
        return layer
    }

    func stop() {
        view?.isPaused = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        groupedPlane.isHidden = true
        groupedPlane.sublayers = nil
        CATransaction.commit()
        content.removeAllChildren()
        tokens.removeAll()
        textures.removeAll()
        groupedImages.removeAll()
        labels.removeAll()
    }

    private func makeToken(_ index: Int) -> SKSpriteNode {
        let node = SKSpriteNode(texture: textures[index], size: tokenSize)
        tokens[index] = node
        content.addChild(node)
        return node
    }

    private func tokenLabel(_ task: (String, Int, Int), grouped: Bool, dark: Bool) -> some View {
        HStack(spacing: 6) {
            harnesses[task.2 % harnesses.count].logo(size: 14).frame(width: 14, height: 14)
            Text(task.0).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 6).frame(width: tokenSize.width, height: tokenSize.height)
        .background(Color(white: dark ? 0.17 : 1), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(grouped ? categories[task.1].1.opacity(0.3) : Color.primary.opacity(0.12), lineWidth: 1)
        }
    }

    private func image<Content: View>(_ content: Content) -> CGImage {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage else { preconditionFailure("Could not render the onboarding token") }
        return image
    }
}
