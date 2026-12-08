struct ReportSample: Identifiable {
    let id: String
    let title: String
    let emoji: String
    let summary: String
    let tags: [String]
    let color: String
    let symbol: String
    let caption: String
    let minutesSinceClose: Double?
    var hasCover = true

    static let samples: [Self] = [
        .init(id: "navigation", title: "让导航回到内容本身", emoji: "🧭",
              summary: "统一阅读入口与返回路径，让每一次切换都保留上下文。", tags: ["产品", "原生"],
              color: "#325a55", symbol: "↗", caption: "A clearer way through.", minutesSinceClose: 25),
        .init(id: "typography", title: "阅读的节奏", emoji: "📖",
              summary: "从字体、留白到信息密度，梳理长篇阅读的层次与节奏。", tags: ["产品"],
              color: "#73513f", symbol: "Aa", caption: "Room for every thought.", minutesSinceClose: 18),
        .init(id: "delivery", title: "一次可靠的交付", emoji: "🚀",
              summary: "收拢构建、验证和发布的证据，让工作以清晰的结果结束。", tags: ["工程"],
              color: "#494f78", symbol: "◎", caption: "From work to outcome.", minutesSinceClose: 11),
        .init(id: "recent", title: "新的工作台", emoji: "🌱",
              summary: "将工作入口放在触手可及的位置，同时保持画布安静。", tags: ["产品"],
              color: "#596447", symbol: "+", caption: "Space to begin again.", minutesSinceClose: 3),
        .init(id: "unread", title: "细节里的原生体验", emoji: "✨",
              summary: "从键盘路径到触控板手势，整理尚待查看的原生交互提案。", tags: ["原生", "未读"],
              color: "#5c5871", symbol: "✳", caption: "Small things, considered.", minutesSinceClose: nil)
    ] + (1...4).map { index in
        .init(id: "new-\(index)", title: "新报告 \(index)", emoji: "📄",
              summary: "尚未访问的报告保留在画布中。", tags: ["工程"],
              color: "#494f78", symbol: "▤", caption: "New report \(index)", minutesSinceClose: nil)
    }
    static let panelSamples: [Self] = (4...9).map { index in
        .init(id: "panel-\(index)", title: "面板成员 \(index)", emoji: "📚",
              summary: "用于检查完整成员、长列表滚动和无封面卡片。", tags: ["产品"],
              color: "#325a55", symbol: "\(index)", caption: "Collection member \(index)",
              minutesSinceClose: 20, hasCover: index != 9)
    }
}
