import Foundation
import Testing
@testable import BubbleZipCore

/// A keychain in memory that counts reads and can refuse access.
private final class FakeItems: KeychainItems, @unchecked Sendable {
    var values: [String: String]
    var refused: Set<String> = []
    var failWrites: Set<String> = []
    var reads: [String] = []

    init(_ values: [String: String] = [:]) { self.values = values }

    func accounts() throws -> [String] { values.keys.sorted() }
    func read(_ account: String) throws -> String? {
        reads.append(account)
        if refused.contains(account) { throw SecretError.keychain(errSecUserCanceled) }
        return values[account]
    }
    func write(_ account: String, _ value: String) throws {
        if failWrites.contains(account) { throw SecretError.keychain(errSecAuthFailed) }
        values[account] = value
    }
    func remove(_ account: String) throws { values[account] = nil }
}

@Suite struct KeychainStoreTests {
    let vault = KeychainSecretStore.vaultAccount
    let old = ["proxy-1": "a", "proxy-endpoint-1": "b", "sub-url-1": "c", "clash-api-secret": "d"]

    private func movedItems() throws -> FakeItems {
        let items = FakeItems(old)
        _ = try KeychainSecretStore(items: items).get("proxy-1")
        items.reads = []
        return items
    }

    @Test func oneReadPerLaunch() throws {
        let items = try movedItems()
        let store = KeychainSecretStore(items: items)
        for _ in 0..<3 { for (k, v) in old { #expect(try store.get(k) == v) } }
        #expect(try store.get("unknown") == nil)
        try store.set("proxy-2", "new")
        #expect(try store.get("proxy-2") == "new")
        #expect(items.reads == [vault])
    }

    @Test func moveKeepsOldItemsUntilTheNextLaunch() throws {
        let items = FakeItems(old)
        let first = KeychainSecretStore(items: items)
        for (k, v) in old { #expect(try first.get(k) == v) }
        #expect(items.values.count == old.count + 1)
        // Looks for the common item, reads every old item once, reads the new one back.
        #expect(items.reads == [vault] + old.keys.sorted() + [vault])

        let second = KeychainSecretStore(items: items)
        for (k, v) in old { #expect(try second.get(k) == v) }
        #expect(Array(items.values.keys) == [vault])
    }

    @Test func refusedOldItemPostponesTheMove() throws {
        let items = FakeItems(old)
        items.refused = ["proxy-1"]
        let store = KeychainSecretStore(items: items)
        #expect(throws: SecretError.self) { try store.get("proxy-1") }
        #expect(throws: SecretError.self) { try store.get("proxy-1") }
        #expect(try store.get("sub-url-1") == "c")
        try store.set("proxy-2", "new")
        #expect(items.values[vault] == nil)
        #expect(items.reads.filter { $0 == "proxy-1" }.count == 1)

        items.refused = []
        let next = KeychainSecretStore(items: items)
        #expect(try next.get("proxy-1") == "a")
        #expect(try next.get("proxy-2") == "new")
        #expect(items.values[vault] != nil)
    }

    @Test func refusedCommonItemIsAskedOnceAndNeverOverwritten() throws {
        let items = try movedItems()
        let before = items.values
        items.refused = [vault]
        let store = KeychainSecretStore(items: items)
        for _ in 0..<3 { #expect(throws: SecretError.self) { try store.get("proxy-1") } }
        #expect(throws: SecretError.self) { try store.set("proxy-1", "x") }
        #expect(throws: SecretError.self) { try store.delete("proxy-1") }
        #expect(items.reads == [vault])
        #expect(items.values == before)
    }

    @Test func damagedCommonItemIsNotOverwritten() throws {
        let items = FakeItems([vault: "not json", "proxy-1": "a"])
        let store = KeychainSecretStore(items: items)
        #expect(throws: SecretError.self) { try store.get("proxy-1") }
        #expect(throws: SecretError.self) { try store.set("proxy-1", "x") }
        #expect(items.values == [vault: "not json", "proxy-1": "a"])
    }

    @Test func deletedSecretDoesNotComeBack() throws {
        let items = FakeItems(old)
        try KeychainSecretStore(items: items).delete("proxy-1")
        let next = KeychainSecretStore(items: items)
        #expect(try next.get("proxy-1") == nil)
        #expect(try next.get("sub-url-1") == "c")
    }

    @Test func failedMoveKeepsWorkingWithOldItems() throws {
        let items = FakeItems(old)
        items.failWrites = [vault]
        let store = KeychainSecretStore(items: items)
        #expect(try store.get("proxy-1") == "a")
        try store.set("proxy-1", "x")
        #expect(items.values["proxy-1"] == "x")
        #expect(items.values[vault] == nil)
    }

    @Test func itemAddedByAnOlderVersionIsTakenIn() throws {
        let items = try movedItems()
        _ = try KeychainSecretStore(items: items).get("proxy-1")
        items.values["proxy-9"] = "late"
        #expect(try KeychainSecretStore(items: items).get("proxy-9") == "late")
        #expect(Array(items.values.keys) == [vault])
        #expect(try KeychainSecretStore(items: items).get("proxy-9") == "late")
    }

    @Test func promptsAreCountedWithoutReading() throws {
        #expect(KeychainSecretStore(items: FakeItems()).expectedPrompts() == 0)
        let items = FakeItems(old)
        #expect(KeychainSecretStore(items: items).expectedPrompts() == old.count)
        #expect(items.reads.isEmpty)
        #expect(KeychainSecretStore(items: try movedItems()).expectedPrompts() == 1)
    }

    @Test func freshInstallStartsEmpty() throws {
        let items = FakeItems()
        let store = KeychainSecretStore(items: items)
        #expect(try store.get("clash-api-secret") == nil)
        try store.set("clash-api-secret", "d")
        #expect(Array(items.values.keys) == [vault])
        #expect(try KeychainSecretStore(items: items).get("clash-api-secret") == "d")
    }

    @Test func homeOfAnotherUserIsReplaced() {
        #expect(UserHome.corrected(current: "/var/root", account: "/Users/a") == "/Users/a")
        #expect(UserHome.corrected(current: nil, account: "/Users/a") == "/Users/a")
        #expect(UserHome.corrected(current: "/Users/a", account: "/Users/a") == nil)
        #expect(UserHome.corrected(current: "/Users/a", account: "") == nil)
    }

    @Test func configIsRefusedWithoutSavedSecrets() throws {
        let full = MemorySecretStore()
        let data = try SampleData.make(secrets: full)
        for mode in [RoutingMode.proxy, .vpn, .mixed] {
            try SecretFields.check(data, mode: mode, secrets: full)
            #expect(throws: SecretError.self) {
                try SecretFields.check(data, mode: mode, secrets: MemorySecretStore())
            }
        }
        var lost = data
        for i in lost.proxies.indices { lost.proxies[i].host = "" }
        #expect(throws: SecretError.self) { try SecretFields.check(lost, mode: .proxy, secrets: full) }
        try SecretFields.check(lost, mode: .vpn, secrets: full)
    }
}
