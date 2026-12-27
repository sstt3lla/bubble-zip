import Foundation
import Testing
@testable import BubbleZipCore

/// Server ids hold the place in the list (`vless-2`), and Cyrillic names leave nothing else in them.
@Suite struct ServerChoiceTests {
    private func parsed(_ list: [(name: String, host: String)]) -> (servers: [VPNServer], outbounds: [String: JSONValue]) {
        LinkParser.servers(fromLinks: list.map {
            "vless://11111111-1111-4111-8111-111111111111@\($0.host):443?type=tcp#"
                + $0.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        })
    }

    private func update(from old: [(String, String)], pinned: Int, to new: [(String, String)]) -> (VPNSubscription, [String: String]) {
        let a = parsed(old), b = parsed(new)
        var s = VPNSubscription(name: "VPN", servers: a.servers, selection: .server(a.servers[pinned].id))
        let moved = s.replaceServers(b.servers, outbounds: b.outbounds, oldOutbounds: a.outbounds)
        return (s, moved)
    }

    private func pinnedName(_ s: VPNSubscription) -> String? {
        guard case .server(let id) = s.selection else { return nil }
        return s.servers.first { $0.id == id }?.name
    }

    @Test func pinnedServerIsFoundAfterReordering() {
        let (s, moved) = update(from: [("Германия", "de.example"), ("Нидерланды", "nl.example")], pinned: 1,
                                to: [("Нидерланды", "nl.example"), ("Германия", "de.example")])
        #expect(pinnedName(s) == "Нидерланды")
        #expect(moved == ["vless-1": "vless-2", "vless-2": "vless-1"])
    }

    @Test func renamedServerIsFoundByItsSettings() {
        let (s, _) = update(from: [("Германия", "de.example"), ("Нидерланды", "nl.example")], pinned: 1,
                            to: [("Нидерланды 2", "nl.example"), ("Германия", "de.example")])
        #expect(pinnedName(s) == "Нидерланды 2")
    }

    @Test func removedServerIsNotReplacedByItsNeighbour() {
        let (s, moved) = update(from: [("Германия", "de.example"), ("Нидерланды", "nl.example")], pinned: 1,
                                to: [("Германия", "de.example"), ("Польша", "pl.example")])
        #expect(s.selection == .automatic)
        #expect(moved["vless-2"] == nil)
    }

    @Test func equalNamesAreToldApartBySettings() {
        let (s, _) = update(from: [("NL", "one.example"), ("NL", "two.example")], pinned: 0,
                            to: [("NL", "two.example"), ("NL", "one.example")])
        #expect(s.selection == .server(s.servers[1].id))
    }

    @Test func sameNameServersStayIndependentAcrossRefresh() {
        let old = parsed([("NL", "one.example"), ("NL", "two.example")])
        let new = parsed([("NL", "two.example"), ("NL", "one.example")])
        var sub = VPNSubscription(name: "VPN", servers: old.servers)
        sub.prefersCleanestStored = true
        let removed = sub.setAutomatic(false, server: old.servers[0])
        let last = sub.setAutomatic(false, server: old.servers[1])
        #expect(removed && !last && sub.choosesCleanest)
        sub.replaceServers(new.servers, outbounds: new.outbounds, oldOutbounds: old.outbounds)
        #expect(sub.automaticServers == [new.servers[0]])
        sub.setAutomatic(true, server: new.servers[1])
        #expect(sub.automaticServers.count == 2)
    }

    @Test func firstClickAfterAllSurvivorsWereExcludedWorks() {
        let servers = [VPNServer(id: "1", name: "A"), VPNServer(id: "2", name: "B")]
        var sub = VPNSubscription(name: "VPN", servers: servers)
        sub.autoExcludedStored = ["A", "B", "gone"]
        sub.setAutomatic(false, server: servers[0])
        #expect(sub.automaticServers == [servers[1]])
        #expect(sub.autoExcludedStored?.contains("gone") == true)
    }

    @Test func autoNeverFallsBackToAManualOnlyServer() throws {
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        let i = try #require(d.subscriptions.firstIndex { $0.id == d.activeVPNID })
        let manual = try #require(d.subscriptions[i].supportedServers.first)
        d.subscriptions[i].servers = [manual, VPNServer(id: "missing", name: "No settings")]
        d.subscriptions[i].setAutomatic(false, server: manual)
        func config(_ mode: RoutingMode) throws -> JSONValue {
            try KitExporter(data: d, secrets: secrets).buildConfig(mode: mode, rulesDir: "/r", fileExists: { _ in true })
        }
        let groups = try config(.split)["outbounds"]?.arrayValue?.compactMap { $0["tag"]?.stringValue } ?? []
        #expect(!groups.contains(KitExporter.vpnFastestTag) && !groups.contains(KitExporter.vpnTag))
        #expect(throws: KitExporter.ExportError.noServers) { try config(.vpn) }
        d.subscriptions[i].selection = .server(manual.id)
        let pinned = try config(.vpn)["outbounds"]?.arrayValue ?? []
        #expect(pinned.first { $0["tag"]?.stringValue == KitExporter.vpnTag }?["default"]?.stringValue == manual.id)
        #expect(!pinned.contains { $0["tag"]?.stringValue == KitExporter.vpnFastestTag })
    }

    @Test func onlyTheServerDiffers() throws {
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        func config() throws -> JSONValue {
            try KitExporter(data: d, secrets: secrets).buildConfig(mode: .split, rulesDir: "/r", fileExists: { _ in true })
        }
        let auto = try config()
        #expect(!KitExporter.differsOnlyInServer(auto, auto))   // the same config is applied for another reason
        let i = try #require(d.subscriptions.firstIndex { $0.id == d.activeVPNID })
        d.subscriptions[i].selection = .server(d.subscriptions[i].supportedServers[1].id)
        let pinned = try config()
        #expect(KitExporter.differsOnlyInServer(auto, pinned))
        d.routing.blockQUIC.toggle()
        #expect(!KitExporter.differsOnlyInServer(auto, try config()))
    }

    /// sing-box itself never drops connections of the VPN: the app does it when the user picks a server.
    @Test func theVPNGroupsKeepOpenConnections() throws {
        let secrets = MemorySecretStore()
        let d = try SampleData.make(secrets: secrets)
        let cfg = try KitExporter(data: d, secrets: secrets).buildConfig(mode: .split, rulesDir: "/r", fileExists: { _ in true })
        for tag in [KitExporter.vpnTag, KitExporter.vpnFastestTag] {
            let group = try #require(cfg["outbounds"]?.arrayValue?.first { $0["tag"]?.stringValue == tag })
            #expect(group["interrupt_exist_connections"] == nil)
        }
        let open = try JSONValue.parse(Data(#"[{"id":"1","chains":["de","vpn-auto"]},{"id":"2","chains":["proxy"]},{"id":"3","chains":["de","vpn-fastest","vpn-auto"]}]"#.utf8))
        #expect(ClashAPI.connectionIDs(through: KitExporter.vpnTag, in: open.arrayValue ?? []) == ["1", "3"])
    }
}
