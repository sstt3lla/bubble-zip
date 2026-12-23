import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct CleanestServerTests {
    typealias C = CleanestServer.Candidate

    @Test func takesTheHighestScore() {
        #expect(CleanestServer.pick([C(id: "a", score: 70, latency: 20), C(id: "b", score: 92, latency: 300)], current: nil) == "b")
        #expect(CleanestServer.pick([C(id: "a", score: 70), C(id: "b", score: 92)], current: "a") == "b")
    }

    @Test func leavesOutServersThatDoNotAnswerOrHaveNoScore() {
        #expect(CleanestServer.pick([C(id: "a", score: 70), C(id: "b", score: 92, isDown: true)], current: "b") == "a")
        #expect(CleanestServer.pick([C(id: "a", score: nil), C(id: "b", score: 40)], current: nil) == "b")
        // Nothing to go by: the fastest server is used.
        #expect(CleanestServer.pick([C(id: "a", score: nil), C(id: "b", score: 40, isDown: true)], current: nil) == nil)
        #expect(CleanestServer.pick([], current: "a") == nil)
    }

    /// One lookup that did not answer costs a few points: not a reason to drop connections.
    @Test func smallDifferenceIsNotWorthASwitch() {
        #expect(CleanestServer.pick([C(id: "a", score: 87), C(id: "b", score: 92)], current: "a") == "a")
        #expect(CleanestServer.pick([C(id: "a", score: 82), C(id: "b", score: 92)], current: "a") == "b")
        #expect(CleanestServer.pick([C(id: "a", score: 87), C(id: "b", score: 92)], current: nil) == "b")
        #expect(CleanestServer.pick([C(id: "a", score: 87, isDown: true), C(id: "b", score: 92)], current: "a") == "b")
    }

    @Test func amongEqualsStaysOrTakesTheQuicker() {
        let equal = [C(id: "a", score: 90, latency: 20), C(id: "b", score: 90, latency: 300), C(id: "c", score: 90)]
        #expect(CleanestServer.pick(equal, current: "b") == "b")
        #expect(CleanestServer.pick(equal, current: nil) == "a")
    }

    /// Data of both earlier and later versions loads, and the choice changes nothing in the config.
    @Test func choiceIsKeptApartFromTheConfig() throws {
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        let i = try #require(d.subscriptions.firstIndex { $0.id == d.activeVPNID })
        #expect(!d.subscriptions[i].choosesCleanest)
        let before = try KitExporter(data: d, secrets: secrets).buildConfig(mode: .mixed, rulesDir: "/r", fileExists: { _ in true })
        d.subscriptions[i].prefersCleanestStored = true
        #expect(d.subscriptions[i].choosesCleanest)
        let after = try KitExporter(data: d, secrets: secrets).buildConfig(mode: .mixed, rulesDir: "/r", fileExists: { _ in true })
        #expect(before == after)
        d.subscriptions[i].selection = .server(d.subscriptions[i].servers[0].id)
        #expect(!d.subscriptions[i].choosesCleanest)
    }

    /// Servers not in use are measured through a switch of their own.
    @Test func checkPortHasItsOwnSwitch() throws {
        let secrets = MemorySecretStore()
        let d = try SampleData.make(secrets: secrets)
        let cfg = try KitExporter(data: d, secrets: secrets).buildConfig(mode: .mixed, rulesDir: "/r", fileExists: { _ in true })
        let obs = cfg["outbounds"]?.arrayValue ?? []
        let check = try #require(obs.first { $0["tag"]?.stringValue == KitExporter.vpnCheckTag })
        let main = try #require(obs.first { $0["tag"]?.stringValue == KitExporter.vpnTag })
        #expect(check["outbounds"]?.stringArray == main["outbounds"]?.stringArray.filter { $0 != KitExporter.vpnFastestTag })
        let inbound = cfg["inbounds"]?.arrayValue?.first { $0["tag"] == "probe-check" }
        #expect(inbound?["listen"] == "127.0.0.1")
        #expect(inbound?["listen_port"]?.intValue == KitExporter.checkPort)
        let rules = cfg["route"]?["rules"]?.arrayValue ?? []
        let rule = try #require(rules.firstIndex { $0["inbound"]?.stringArray == ["probe-check"] })
        #expect(rules[rule]["outbound"]?.stringValue == KitExporter.vpnCheckTag)
        #expect(rules.prefix(rule).allSatisfy { $0["inbound"] != nil })
    }
}
