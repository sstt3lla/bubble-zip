import Foundation
import Testing
@testable import BubbleZip
@testable import BubbleZipCore

/// The app's model on the simulated Mac of the sandbox. Nothing real is touched.
@MainActor
@Suite(.serialized) struct AppModelTests {
    private func model(_ scenario: String) async -> (AppModel, SandboxEngine) {
        var options = LaunchOptions()
        options.sandbox = true
        options.sandboxDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("bz-model-\(UUID().uuidString)")
        options.scenario = scenario
        let model = AppModel(options: options)
        let engine = model.engine as! SandboxEngine
        engine.delay = .milliseconds(20)
        await model.refresh()
        await model.applyNow(startIfStopped: true)
        engine.mutate { $0.actions = [] }
        return (model, engine)
    }

    private func wait(_ done: () -> Bool) async {
        for _ in 0..<60 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func clean(_ engine: SandboxEngine) { try? FileManager.default.removeItem(at: engine.directory) }

    @Test func choosingAServerRestartsNothing() async throws {
        let (model, engine) = await model("vpn")
        defer { clean(engine) }
        let vpn = try #require(model.data.activeVPN)
        let server = vpn.supportedServers[1].id
        model.selectServer(.server(server), in: vpn.id)
        await wait { engine.load().actions.contains { $0.contains("config applied") } }
        #expect(engine.load().actions.contains { $0.contains("server switched live") })
        #expect(!engine.load().actions.contains { $0.contains("restarted") })
        #expect(await engine.currentServer(group: KitExporter.vpnTag) == server)
        model.selectServer(.automatic, in: vpn.id)
        await wait { engine.load().actions.filter { $0.contains("config applied") }.count == 2 }
        #expect(!engine.load().actions.contains { $0.contains("restarted") })
        await model.refresh()
        #expect(await engine.currentServer(group: KitExporter.vpnTag) == KitExporter.vpnFastestTag)
    }

    @Test func theLastOfTwoQuickChoicesWins() async throws {
        let (model, engine) = await model("vpn")
        defer { clean(engine) }
        let vpn = try #require(model.data.activeVPN)
        let first = vpn.supportedServers[1].id, second = vpn.supportedServers[2].id
        model.selectServer(.server(first), in: vpn.id)
        model.selectServer(.server(second), in: vpn.id)
        await wait { engine.load().actions.contains { $0.contains("selector") && $0.contains(second) } }
        #expect(await engine.currentServer(group: KitExporter.vpnTag) == second)
        #expect(!engine.load().actions.contains { $0.contains("restarted") })
    }

    @Test func aNewRuleCanDownloadItsDatabase() async {
        let (model, engine) = await model("proxy")
        defer { clean(engine) }
        model.data.mode = .mixed
        await model.applyNow()
        engine.mutate { $0.actions = [] }
        model.data.routing.ruleSets.append(RuleSet(name: "New", rules: [Rule(name: "x", kind: .website, values: ["geosite:github"], route: .vpn)]))
        await wait { model.lastError != nil || engine.load().actions.contains { $0.contains("config applied") } }
        #expect(model.lastError == nil)
        #expect(FileManager.default.fileExists(atPath: model.rulesDirectory.appendingPathComponent("geosite-github.srs").path))
        #expect(engine.load().actions.contains { $0.contains("restarted") })
    }

    @Test func anUpdateOfTheListKeepsThePinnedServerAndItsScore() async throws {
        let (model, engine) = await model("vpn")
        defer { clean(engine) }
        // The saved list is in another order than the one the provider sends now.
        let links = try LinkParser.subscriptionLinks(from: SandboxEngine.lumenSubscription)
        let old = LinkParser.servers(fromLinks: links.reversed())
        let i = try #require(model.data.subscriptions.firstIndex { $0.id == model.data.activeVPNID })
        var sub = model.data.subscriptions[i]
        let pinned = try #require(old.servers.first { $0.name == "Germany 1" })
        try model.secrets.set(sub.outboundsSecretKey, String(decoding: try JSONValue.object(old.outbounds).encoded(pretty: false), as: UTF8.self))
        sub.servers = old.servers
        sub.selection = .server(pinned.id)
        model.data.subscriptions[i] = sub
        func key(_ id: String) -> String { AppModel.ScoreTarget.vpn(sub.id, server: id).key }
        model.ipScores = [key(pinned.id): IPPassport.evaluate(ip: "203.0.114.7", answers: [:])]
        await model.refreshSubscription(sub.id, quiet: true)
        let now = model.data.subscriptions[i]
        let same = try #require(now.servers.first { $0.name == "Germany 1" })
        #expect(same.id != pinned.id)
        #expect(now.selection == .server(same.id))
        #expect(Array(model.ipScores.keys) == [key(same.id)])
    }

    @Test func vpnModeLeavesTheProxyAlone() async throws {
        let (model, engine) = await model("demo")
        defer { clean(engine) }
        let proxy = try #require(model.data.activeProxyID)
        await model.measureHealth()
        #expect(model.latency[proxy.uuidString] != nil)
        model.data.mode = .vpn
        await model.applyNow()
        await model.measureHealth()
        #expect(model.latency[proxy.uuidString] == nil)
        #expect(model.canCheckIPScore(.proxy(proxy)))   // on the side, with its own sing-box
    }

    @Test func theSameRuleDatabaseRestartsNothing() async throws {
        let (model, engine) = await model("demo")
        defer { clean(engine) }
        let urls = ["geosite-test": "https://example.com/geosite-test.srs"]
        try await model.ensureRuleFiles(urls, force: true)
        #expect(model.appliedConfigHash == nil)   // new content: the service has to take it
        await model.applyNow()
        #expect(model.appliedConfigHash != nil)
        engine.mutate { $0.actions = [] }
        try await model.ensureRuleFiles(urls, force: true)
        await model.applyNow()
        #expect(!engine.load().actions.contains { $0.contains("config applied") })
    }

    @Test func settingsChangedWhileTheServiceIsDownAreApplied() async {
        let (model, engine) = await model("demo")
        defer { clean(engine) }
        engine.mutate { $0.running = false }
        await model.refresh()
        let before = model.appliedConfigHash
        model.data.routing.blockQUIC.toggle()
        await model.applyNow()
        #expect(model.appliedConfigHash == before)   // nothing was applied, nothing is claimed
        engine.mutate { $0.running = true }          // launchd brought it back
        await model.refresh()
        await wait { engine.load().actions.contains { $0.contains("config applied") } }
        #expect(engine.load().actions.contains { $0.contains("restarted") })
        #expect(model.appliedConfigHash != before)
    }

    @Test func aMissingWallIsShownAndRepaired() async {
        let (model, engine) = await model("proxy")
        defer { clean(engine) }
        #expect(!model.wallIsDown)
        engine.mutate { $0.wallLoaded = false }
        await model.refresh()
        #expect(!model.wallIsDown)   // one miss can be a restart
        await model.refresh()
        #expect(model.wallIsDown)
        #expect(!model.headerSubtitle.contains("The wall is up"))
        #expect(model.issues.contains { $0.id == "wall" && $0.action == .repairLeak })
        try? await engine.repairLeakProtection()
        await model.refresh()
        #expect(!model.wallIsDown)
    }

    // MARK: Following the cleanest server

    /// The VPN set to "Auto (cleanest)" with these IP scores, in the order of the servers.
    private func cleanest(_ scores: [Int]) async throws -> (AppModel, SandboxEngine, [String]) {
        let (model, engine) = await model("vpn")
        let i = try #require(model.data.subscriptions.firstIndex { $0.id == model.data.activeVPNID })
        let ids = model.data.subscriptions[i].automaticServers.map(\.id)
        try #require(ids.count >= scores.count)
        setScores(scores, of: ids, in: model)
        model.data.subscriptions[i].prefersCleanestStored = true
        await model.applyNow()
        model.failures = [:]
        engine.mutate { $0.actions = [] }
        return (model, engine, ids)
    }

    private func setScores(_ scores: [Int], of ids: [String], in model: AppModel) {
        model.ipScores = [:]
        for (id, score) in zip(ids, scores) {
            var report = IPPassport.evaluate(ip: "203.0.114.7", answers: [:])
            report.score = score
            model.ipScores[AppModel.ScoreTarget.vpn(model.data.activeVPNID!, server: id).key] = report
        }
    }

    @Test func cleanestTakesTheBestScoreAndStaysForAFewPoints() async throws {
        let (model, engine, ids) = try await cleanest([70, 90])
        defer { clean(engine) }
        await model.followSelection()
        #expect(model.cleanestServerID == ids[1])
        #expect(await engine.currentServer(group: KitExporter.vpnTag) == ids[1])
        setScores([95, 90], of: ids, in: model)
        await model.followSelection()
        #expect(model.cleanestServerID == ids[1])
        setScores([100, 90], of: ids, in: model)
        await model.followSelection()
        #expect(model.cleanestServerID == ids[0])
        #expect(!engine.load().actions.contains { $0.contains("restarted") })
    }

    @Test func cleanestLeavesAServerThatIsDown() async throws {
        let (model, engine, ids) = try await cleanest([70, 90])
        defer { clean(engine) }
        await model.followSelection()
        model.failures[ids[1]] = 1   // one unanswered check is not enough
        await model.followSelection()
        #expect(model.cleanestServerID == ids[1])
        model.failures[ids[1]] = 2
        await model.followSelection()
        #expect(model.cleanestServerID == ids[0])
        model.failures = [:]         // it answers again, but is left out for a while
        await model.followSelection()
        #expect(model.cleanestServerID == ids[0])
    }

    @Test func cleanestWithoutScoresIsTheFastest() async throws {
        let (model, engine, _) = try await cleanest([])
        defer { clean(engine) }
        await model.followSelection()
        #expect(model.cleanestServerID == nil)
        #expect(await engine.currentServer(group: KitExporter.vpnTag) == KitExporter.vpnFastestTag)
    }

    /// A switch nobody asked for must not break a download.
    @Test func onlyAChoiceOrADeadServerClosesConnections() async throws {
        let (model, engine, ids) = try await cleanest([70, 90])
        defer { clean(engine) }
        func closed() -> Bool { engine.load().actions.contains { $0.contains("old connections closed") } }
        setScores([100, 70], of: ids, in: model)
        await model.followSelection()
        #expect(engine.load().actions.contains { $0.contains("selector") && $0.contains(ids[0]) })
        #expect(!closed())
        model.failures[ids[0]] = 2
        await model.followSelection()
        #expect(closed())
        engine.mutate { $0.actions = [] }
        model.selectServer(.server(ids[0]), in: model.data.activeVPNID!)
        await wait(closed)
        #expect(closed())
    }
}
