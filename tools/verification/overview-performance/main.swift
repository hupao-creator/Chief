import AppKit
import Darwin
import Foundation
import ChiefCore
import ChiefPluginAPI
import ChiefHarnessCodex
@testable import ChiefUI

private struct Failure: Error { let message: String }

private func cpuSeconds() -> Double {
    var value = rusage()
    getrusage(RUSAGE_SELF, &value)
    return Double(value.ru_utime.tv_sec + value.ru_stime.tv_sec)
        + Double(value.ru_utime.tv_usec + value.ru_stime.tv_usec) / 1e6
}

@MainActor private final class Fixture {
    let workspace: NativeWorkspaceModel
    let model: NativeOverviewWorkspaceModel
    let authority = UUID()
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("overview-cpu-\(UUID())")
        workspace = NativeWorkspaceModel(client: RuntimeClient(profile: try RuntimeProfile(dataDirectory: directory)),
            preferences: DesktopPreferences(directory: directory),
            plugins: try .init(harnesses: [AnyHarnessPlugin(CodexHarnessPlugin())], sidecards: [], applications: []))
        model = NativeOverviewWorkspaceModel(workspace: workspace, applications: .init(
            projectionCapabilities: { _, _ in throw Failure(message: "No fixture applications") },
            rendererContext: { _, _, _ in throw Failure(message: "No fixture applications") }))
    }

    func install(_ snapshot: JSONValue) throws {
        let initial = workspace.catalog.revision < 0
        try workspace.catalog.install(snapshot)
        model.receive(initial ? .snapshot(snapshot, authority: authority)
            : .mutation(.object([:]), state: snapshot, authority: authority))
        guard model.error == nil else { throw Failure(message: model.error!) }
    }

    func close() async {
        await model.stop()
        await workspace.client.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

private func snapshot(count: Int) throws -> JSONValue {
    let threads = try (0..<count).map { index -> JSONValue in
        let scope = index % 10, tag = (index / 10) % 5
        let name = "主题 \(tag)"
        return try HarnessThread(id: JSONText("card-\(index)"), harnessID: "codex", revision: 0,
            sessionState: .null, observation: .init(latestExecution: try PublicExecution(
                executionID: JSONText("execution-\(index)"), status: .completed,
                startedAt: 1, finishedAt: 2)),
            cwd: JSONText("/fixture/目录-\(scope)"), settings: .object([:]), createdAt: Double(index), updatedAt: Double(index + 2),
            title: JSONText("Card \(index) — 界面设计 Café"), tags: [JSONText(name)],
            tagEmojis: [JSONText(name): "🔧"], directoryTag: JSONText("目录-\(scope)"),
            directoryScope: JSONText("/fixture/目录-\(scope)")).json
    }
    return .object(["revision": .integer(0), "settingsRevision": .integer(0),
        "defaultCwd": .text("/fixture"), "settings": .object([:]), "threads": .array(threads),
        "applicationThreads": .array([]), "executions": .array([])])
}

@MainActor private func measure(_ name: String, count: Int, iterations: Int,
                                action: (Int) throws -> Void) rethrows -> [String: Any] {
    for iteration in 0..<3 { try action(iteration) }
    var elapsed: [Double] = []
    let cpu = cpuSeconds()
    for iteration in 0..<iterations {
        let start = DispatchTime.now().uptimeNanoseconds
        try action(iteration)
        elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }
    return ["scenario": name, "count": count, "iterations": iterations,
        "elapsedMs": elapsed, "processCPUSeconds": cpuSeconds() - cpu]
}

/// Times focus dispatch and then waits for the observable badge to include the peer's receipt.
@MainActor private func measureSharedReading(peer: Bool, output: URL) async throws {
    let count = 5_000
    let fixture = try Fixture()
    let other = DesktopPreferences(directory: fixture.directory).threadReadHistory
    func mark(_ index: Int) throws {
        try other.markRead(.init(threadID: JSONText("card-\(index)"), typeID: "agent"),
                           version: JSONText("execution-\(index)"))
    }
    func unreadCount() -> Int { fixture.model.filters.reduce(0) { $0 + $1.unreadCount } }
    func awaitCount(_ expected: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while unreadCount() != expected {
            guard ContinuousClock.now < deadline, fixture.model.error == nil else {
                throw Failure(message: "Expected \(expected) unread tasks, observed \(unreadCount())")
            }
            await Task.yield()
        }
    }

    try mark(count - 1)
    try fixture.install(snapshot(count: count))
    guard let tag = fixture.model.filters.first?.children.first else { throw Failure(message: "Missing tag") }
    fixture.model.selectRailChoice(.tag(tag))
    try await awaitCount(count - 1)
    let foreground = NativeOverviewPresentationFacts()
    var background = foreground
    background.focused = false
    var dispatch: [UInt64] = [], convergence: [UInt64] = [], badges: [Int] = []
    for i in 0..<28 {
        fixture.model.setPresentation(background)
        if peer { try mark(i) }
        let start = DispatchTime.now().uptimeNanoseconds
        fixture.model.setPresentation(foreground)
        let returned = DispatchTime.now().uptimeNanoseconds
        try await awaitCount(count - 1 - (peer ? i + 1 : 0))
        let settled = DispatchTime.now().uptimeNanoseconds
        if i >= 3 {
            dispatch.append(returned - start)
            convergence.append(settled - start)
            badges.append(unreadCount())
        }
    }
    let result: [String: Any] = ["scenario": peer ? "peer" : "stable", "count": count, "warmups": 3,
                                "dispatchNs": dispatch, "convergenceNs": convergence, "unread": badges]
    try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: output)
    await fixture.close()
}

@main struct OverviewPerformanceMain {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        if args.count == 4, args[1] == "shared-reading", ["stable", "peer"].contains(args[2]) {
            try await measureSharedReading(peer: args[2] == "peer", output: URL(fileURLWithPath: args[3]))
            return
        }
        guard CommandLine.arguments.count == 2 else { throw Failure(message: "Expected output JSON path") }
        let startedAt = ISO8601DateFormatter().string(from: Date())
        let initialThermalState = ProcessInfo.processInfo.thermalState.rawValue
        var records: [[String: Any]] = []
        for count in [0, 5, 30, 100, 500] {
            let catalog = try snapshot(count: count)
            let firstSpaceCount = (count + 9) / 10
            var fresh: [Double] = []
            for _ in 0..<5 {
                let fixture = try Fixture()
                let start = DispatchTime.now().uptimeNanoseconds
                try fixture.install(catalog)
                fresh.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                guard fixture.model.items.count == firstSpaceCount else { throw Failure(message: "Initial membership mismatch") }
                await fixture.close()
            }
            records.append(["scenario": "fresh-model", "count": count, "iterations": 5, "elapsedMs": fresh])
            let fixture = try Fixture()
            try fixture.install(catalog)
            let n = count < 100 ? 50 : 20
            records.append(try measure("unchanged-catalog-admission", count: count, iterations: n) { _ in
                try fixture.workspace.catalog.install(catalog)
            })
            records.append(try measure("unchanged-delivery", count: count, iterations: n) { _ in
                try fixture.install(catalog)
            })
            records.append(measure("warm-reconcile", count: count, iterations: n) { _ in
                fixture.model.refreshCardExtensions()
            })
            let filters = fixture.model.filters + fixture.model.filters.flatMap(\.children)
            records.append(measure("filter-switch", count: count, iterations: n) { i in
                fixture.model.selectTag(i.isMultiple(of: 3) || filters.isEmpty ? nil : filters[i % filters.count])
            })
            fixture.model.selectTag(nil)
            guard fixture.model.items.count == firstSpaceCount, fixture.model.error == nil else { throw Failure(message: "Final membership mismatch") }
            records.append(["scenario": "counters", "count": count, "membershipBuilds": fixture.model.membershipBuildCount])
            await fixture.close()
        }
        for count in [5, 6, 12, 30] {
            let members = (0..<count).map { NativeOverviewMember(id: "layout-\($0)", columns: count <= 6 && $0 == 0 ? 2 : 1, rows: 1) }
            records.append(try measure("layout-initial", count: count, iterations: 5) { _ in
                _ = try NativeOverviewLayout.solve(members: members,
                    windowSize: .init(width: 1440, height: 780))
            })
            records.append(try measure("layout-resize", count: count, iterations: 5) { i in
                let result = try NativeOverviewLayout.solve(members: members,
                    windowSize: .init(width: i.isMultiple(of: 2) ? 900 : 1440, height: 780))
                guard result.placements.count == count else { throw Failure(message: "Layout membership mismatch") }
            })
        }
        let spans = [(1, 2), (2, 1), (1, 2), (1, 1), (2, 1)]
        let mixed = spans.enumerated().map { index, span in
            NativeOverviewMember(id: "mixed-\(index)", columns: span.0, rows: span.1)
        }
        records.append(try measure("layout-mixed-resize", count: mixed.count, iterations: 50) { i in
            let geometry = try NativeOverviewLayout.solve(members: mixed,
                windowSize: .init(width: i.isMultiple(of: 2) ? 900 : 1440, height: 900))
            guard geometry.placements.count == mixed.count else { throw Failure(message: "Mixed layout lost a card") }
        })
        let output: [String: Any] = ["schema": 1, "startedAt": startedAt,
            "endedAt": ISO8601DateFormatter().string(from: Date()), "initialThermalState": initialThermalState,
            "os": ProcessInfo.processInfo.operatingSystemVersionString, "cpuCount": ProcessInfo.processInfo.processorCount,
            "physicalMemory": ProcessInfo.processInfo.physicalMemory, "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
            "pid": ProcessInfo.processInfo.processIdentifier, "configuration": "Release -O, -enable-testing, recorder off",
            "boundary": "Synchronous production CPU paths; no GUI, Runtime, GPU, frame/presentation or provider measurement",
            "records": records]
        try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}
