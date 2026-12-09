import Foundation
import Observation
import ChiefPluginAPI
@testable import ChiefUI

struct CollectionProjection {
    let members: [ReportSample]
    let individual: [ReportSample]

    init(reports: [ReportSample], tag: String, closedAt: [String: Date], now: Date, windowSize: CGSize) {
        let visible = reports.filter { tag == "全部" || $0.tags.contains(tag) }
        let ranked = visible.sorted { (closedAt[$0.id] ?? now) < (closedAt[$1.id] ?? now) }
        let idle = ranked.prefix { report in
            ApplicationCollectionReading(lastClosedAt: closedAt[report.id]?.timeIntervalSince1970).isIdle(
                createdAt: now.timeIntervalSince1970, now: now.timeIntervalSince1970)
        }.count
        let cards = visible.map { NativeOverviewMember(id: $0.id, columns: 1, rows: $0.hasCover ? 2 : 1) }
        let group = NativeOverviewCollectionBudget(card: .init(id: "collection", columns: 1, rows: 2),
            rankedIDs: ranked.map(\.id), idleCount: idle)
        let count = try! NativeOverviewCollectionBudget.memberCounts(in: cards, groups: [group], windowSize: windowSize)[0]
        members = Array(ranked.prefix(count))
        let collected = Set(members.map(\.id))
        individual = visible.filter { !collected.contains($0.id) }
    }
}

struct CarouselSelection {
    private(set) var id: String
    init(first: String) { id = first }
    mutating func step(_ direction: Int, members: [ReportSample]) {
        guard !members.isEmpty else { return }
        let index = members.firstIndex { $0.id == id } ?? 0
        id = members[(index + direction % members.count + members.count) % members.count].id
    }
}

@MainActor @Observable final class DemoModel {
    static let tags = ["全部", "产品", "原生", "工程", "未读"]
    var manyMembers = false
    var archived: Set<String> = []
    var reports: [ReportSample] {
        (ReportSample.samples + (manyMembers ? ReportSample.panelSamples : [])).filter { !archived.contains($0.id) }
    }
    var tag = "全部"
    var windowSize = CGSize(width: 1192, height: 780)
    var closedAt: [String: Date] = [:]
    var now: Date
    var offset: TimeInterval = 0
    var reading: ReportSample?

    init(now: Date) { self.now = now; reset(at: now) }
    var projection: CollectionProjection {
        .init(reports: reports, tag: tag, closedAt: closedAt, now: now, windowSize: windowSize)
    }
    func reset(at date: Date = .now) {
        offset = 0; now = date; reading = nil
        archived.removeAll()
        closedAt = Dictionary(uniqueKeysWithValues: (ReportSample.samples + ReportSample.panelSamples).compactMap { report in
            report.minutesSinceClose.map { (report.id, date.addingTimeInterval(-$0 * 60)) }
        })
    }
    func open(_ report: ReportSample) { reading = report }
    // Explicit fixture for a qualifying long read; real visit semantics are
    // exported by ProductionProjection through the production Host.
    func closeAfterLongRead(_ report: ReportSample) { closedAt[report.id] = now }
    func tick(at date: Date = .now) { now = date.addingTimeInterval(offset) }
    func advanceDemoTime() { offset += 86_400; tick() }

    // A windowless data export uses the same projection and selection as the UI.
    // It does not mount AppKit/WebKit or claim to verify gestures or pixels.
    static func describe() throws {
        let instant = Date(timeIntervalSince1970: 1_800_000_000)
        let model = DemoModel(now: instant)
        func snapshot(_ name: String) -> [String: Any] {
            ["scenario": name, "tag": model.tag,
             "collection": model.projection.members.map(\.id),
             "individual": model.projection.individual.map(\.id)]
        }
        var rows = [[String: Any]]()
        for tag in tags { model.tag = tag; rows.append(snapshot("initial")) }
        model.tag = "全部"
        var selection = CarouselSelection(first: model.projection.members[0].id)
        var pages = [selection.id]
        for _ in 0..<3 { selection.step(1, members: model.projection.members); pages.append(selection.id) }
        rows.append(["scenario": "carousel-forward-wrap", "pages": pages])
        selection.step(-1, members: model.projection.members)
        rows.append(["scenario": "carousel-backward-wrap", "page": selection.id])
        model.offset = 86_400
        model.tick(at: instant)
        rows.append(snapshot("one-day-later"))
        model.reset(at: instant)
        model.closeAfterLongRead(model.reports[0])
        rows.append(snapshot("engaged-member"))
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
