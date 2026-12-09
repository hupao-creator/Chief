import ChiefComposition
import ChiefCore
import ChiefPluginAPI
import Testing

/// Exercise the registered Harness projection, including native-only configuration
/// fields that a model-label comparison would lose.
private struct RoleCase: Codable {
    var seed: UInt64
    var offset: Int
    var roles: [String]?
}

struct NativeOverviewRoleProperties {
    @Test @MainActor func onlyMatchingConfigurationsUseTheFirstRole() throws {
        let budget = try PropertyBudget(defaultCases: 64)
        let plugins = try NativePlugins.make().harnesses
        let replay = try propertyReplay(RoleCase.self)
        let cases = replay.map { [$0] } ?? (0..<budget.cases).map { RoleCase(seed: budget.seed &+ UInt64($0), offset: $0) }
        for trace in cases {
            let seed = trace.seed, offset = trace.offset
            var random = SplitMix64(seed: seed)
            let harnesses: [JSONText] = ["codex", "claude", "pi", "opencode", "agy"]
            let harness = harnesses[offset % harnesses.count]
            let effort = ["medium", "high"].randomElement(using: &random)!
            var options: [JSONText: JSONValue] = ["model": .text("model-" + String(random.next()))]
            if harness != "agy" { options["thinking"] = .object(["mode": .text("effort"), "effort": .text(effort)]) }
            switch harness {
            case "codex": options["serviceTier"] = .text(Bool.random(using: &random) ? "priority" : "default")
            case "pi", "opencode":
                options["provider"] = .text("provider-" + String(random.next()))
                options[harness == "pi" ? "thinkingLevel" : "variant"] = .text(effort)
            default: break
            }
            var settings = options
            if ["codex", "claude"].contains(harness), Bool.random(using: &random) {
                settings["thinking"] = nil
                settings["effort"] = .text(effort)
            }
            settings["executablePath"] = .text("/unused/" + String(random.next()))
            let isChief = offset % 9 == 1
            let historical = offset % 9 == 2
            let thread = try HarnessThread(id: JSONText("worker-" + String(seed)), harnessID: harness, revision: 1,
                sessionState: .null, observation: .init(), cwd: "/tmp", settings: .object(settings),
                createdAt: 1, updatedAt: 2, title: "Task", tags: [], archived: historical ? true : nil,
                moku: isChief ? true : nil, mokuHistory: historical, transcript: isChief ? .array([]) : nil)
            let snapshot = try plugins.require(harness).projectOverview(input: .init(thread: thread), availableColumns: 1)
            func role(_ id: String, harnessID: JSONText, fields: [JSONText: JSONValue]) -> JSONValue {
                .object(["id": .text(id), "harnessId": .string(harnessID), "whenToUse": .text(id), "options": .object(fields)])
            }
            var unrelated = [role("another Harness", harnessID: "another", fields: options)]
            for key in options.keys.sorted(by: { $0.string < $1.string }) {
                var changed = options
                changed[key] = key == "thinking" ? .object(["mode": .text("fixed")]) : .text("other-choice")
                unrelated.append(role(key.string, harnessID: harness, fields: changed))
            }
            unrelated.shuffle(using: &random)
            let one = role("one", harnessID: harness, fields: options)
            let two = role("two", harnessID: harness, fields: options)
            func failure(_ roles: [JSONValue]) -> Bool {
                let expected = isChief || historical ? nil : roles.first { $0 == one || $0 == two }
                return snapshot.matchedTaskRole(in: roles) != expected
            }
            let all = unrelated + [one, two]
            let samples = trace.roles.map { ids in
                [ids.compactMap { id in all.first { $0["id"] == .text(id) } }]
            } ?? [all, unrelated + [two, one], unrelated]
            if var failed = samples.first(where: failure) {
                // Remove dispensable candidates while preserving the same mismatch.
                for index in failed.indices.reversed() {
                    var reduced = failed
                    reduced.remove(at: index)
                    if failure(reduced) { failed = reduced }
                }
                let shrunk = RoleCase(seed: seed, offset: offset, roles: failed.compactMap { $0["id"]?.stringValue })
                try propertyEvidence(trace, name: "original.json")
                try propertyEvidence(shrunk, name: "reduced.json")
                throw PropertyFailure("seed=\(seed) harness=\(harness.string) conflicting roles=\(shrunk.roles ?? [])")
            }
        }
        print("PBT PASS PBT-OVERVIEW-ROLE seed=\(budget.seed) cases=\(cases.count) replay=\(replay != nil)")
    }
}
