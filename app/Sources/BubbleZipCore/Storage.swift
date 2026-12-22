import Foundation
import Security

// MARK: - Secrets

/// Proxy passwords, subscription URLs and server keys. In the real app they
/// live in the Keychain; the sandbox keeps them in its own folder.
public protocol SecretStore: AnyObject, Sendable {
    func get(_ key: String) throws -> String?
    func set(_ key: String, _ value: String) throws
    func delete(_ key: String) throws
}

public enum SecretError: LocalizedError {
    case keychain(OSStatus)
    case damaged
    /// macOS did not let the app read what it saved.
    case unreadable
    /// The settings name a connection whose saved address, password or servers are gone.
    case missing(String)

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let msg = SecCopyErrorMessageString(status, nil) as String? ?? L("error \(status)")
            return L("Keychain: \(msg)")
        case .damaged:
            return L("Keychain: the saved Bubble Zip passwords cannot be read")
        case .unreadable:
            return L("Bubble Zip could not read its saved passwords in the Keychain, so nothing was changed. Quit Bubble Zip and open it again from Applications. If macOS asks, choose Always Allow. Don’t press Reset To Defaults.")
        case .missing(let name):
            return L("The saved address or password of \(name) is not in the Keychain, so nothing was changed. Open Connections and enter it again.")
        }
    }
}

/// The raw keychain items of one service. A protocol, so tests can count reads
/// and refuse access without touching the real keychain.
protocol KeychainItems: Sendable {
    /// Account names only. Never shows a system prompt.
    func accounts() throws -> [String]
    func read(_ account: String) throws -> String?
    func write(_ account: String, _ value: String) throws
    func remove(_ account: String) throws
}

/// Generic passwords in the login keychain. Items created by the app are
/// trusted only for the app's own code signature, so other programs
/// (including scripts and AI agents) get a system prompt instead of the value.
struct LoginKeychainItems: KeychainItems {
    let service: String

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func accounts() throws -> [String] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecReturnAttributes as String: true,
                                kSecMatchLimit as String: kSecMatchLimitAll]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound {
            // No keychain at all also reads as "not found". It must not pass for
            // "nothing saved yet": a write would then make macOS offer to reset the keychain.
            var keychain: SecKeychain?
            let found = SecKeychainCopyDefault(&keychain)
            guard found == errSecSuccess else { throw SecretError.keychain(found) }
            return []
        }
        guard status == errSecSuccess, let items = out as? [[String: Any]] else { throw SecretError.keychain(status) }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    func read(_ account: String) throws -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw SecretError.keychain(status) }
        return String(data: data, encoding: .utf8)
    }

    func write(_ account: String, _ value: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(account)
            q[kSecValueData as String] = data
            q[kSecAttrLabel as String] = "Bubble Zip: \(account.split(separator: "-").first ?? "secret")"
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let add = SecItemAdd(q as CFDictionary, nil)
            guard add == errSecSuccess else { throw SecretError.keychain(add) }
        } else if status != errSecSuccess {
            throw SecretError.keychain(status)
        }
    }

    func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretError.keychain(status) }
    }
}

/// All secrets in one keychain item, read once per launch and then kept in
/// memory. macOS asks for access per item, and asks again after every update of
/// an app without a Developer ID signature, so one item means one prompt.
///
/// Versions up to 2.3.2 kept one item per secret. They are copied on the first
/// launch and removed on a later one, after the common item was read back.
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    static let vaultAccount = "secrets"

    private enum State {
        case notLoaded
        case vault([String: String])
        /// Some old items were refused: work with the old items as they are
        /// and try the move again on the next launch.
        case separateItems([String: String], refused: [String: Error])
        /// The common item was refused or is damaged. Remembered until the next
        /// launch, so the prompt does not come back on every read, and never
        /// overwritten.
        case unavailable(Error)
    }

    private let items: KeychainItems
    private let lock = NSLock()
    private var state = State.notLoaded

    public convenience init(service: String = "Bubble Zip") {
        self.init(items: LoginKeychainItems(service: service))
    }

    init(items: KeychainItems) { self.items = items }

    /// How many times macOS will ask when a new build first reads the secrets:
    /// once for the common item, or once per item of the old layout, which has
    /// to be moved. Reads names only, so it asks nothing itself.
    public func expectedPrompts() -> Int {
        let accounts = (try? items.accounts()) ?? []
        return accounts.contains(Self.vaultAccount) ? 1 : accounts.count
    }

    public func get(_ key: String) throws -> String? {
        try lock.withLock {
            switch loaded() {
            case .vault(let dict): return dict[key]
            case .separateItems(let dict, let refused):
                if let error = refused[key] { throw error }
                return dict[key]
            case .unavailable(let error): throw error
            case .notLoaded: return nil
            }
        }
    }

    public func set(_ key: String, _ value: String) throws {
        try lock.withLock {
            switch loaded() {
            case .vault(var dict):
                guard dict[key] != value else { return }
                dict[key] = value
                try saveVault(dict)
                state = .vault(dict)
            case .separateItems(var dict, var refused):
                try items.write(key, value)
                dict[key] = value
                refused[key] = nil
                state = .separateItems(dict, refused: refused)
            case .unavailable(let error): throw error
            case .notLoaded: return
            }
        }
    }

    public func delete(_ key: String) throws {
        try lock.withLock {
            switch loaded() {
            case .vault(var dict):
                // The old item goes first: if it stayed, the next launch would bring the secret back.
                try items.remove(key)
                guard dict.removeValue(forKey: key) != nil else { return }
                try saveVault(dict)
                state = .vault(dict)
            case .separateItems(var dict, var refused):
                try items.remove(key)
                dict[key] = nil
                refused[key] = nil
                state = .separateItems(dict, refused: refused)
            case .unavailable(let error): throw error
            case .notLoaded: return
            }
        }
    }

    // MARK: Loading (called under the lock)

    private func loaded() -> State {
        if case .notLoaded = state { state = load() }
        return state
    }

    private func load() -> State {
        do {
            let old = try items.accounts().filter { $0 != Self.vaultAccount }
            guard let text = try items.read(Self.vaultAccount) else { return moveToVault(old) }
            var dict = try Self.decode(text)
            // Written by an older version after the move: take them in as well.
            let missing = old.filter { dict[$0] == nil }
            var refused = Set<String>()
            for account in missing {
                do { dict[account] = try items.read(account) } catch { refused.insert(account) }
            }
            if refused.count < missing.count { try saveVault(dict) }
            // The common item is readable, so the old copies are no longer needed.
            for account in old where dict[account] != nil { try? items.remove(account) }
            return .vault(dict)
        } catch {
            return .unavailable(error)
        }
    }

    private func moveToVault(_ old: [String]) -> State {
        var dict: [String: String] = [:]
        var refused: [String: Error] = [:]
        for account in old {
            do { dict[account] = try items.read(account) } catch { refused[account] = error }
        }
        guard refused.isEmpty else { return .separateItems(dict, refused: refused) }
        guard !dict.isEmpty else { return .vault([:]) }
        do {
            try saveVault(dict)
            guard let text = try items.read(Self.vaultAccount), try Self.decode(text) == dict else { throw SecretError.damaged }
            return .vault(dict)
        } catch {
            try? items.remove(Self.vaultAccount)
            return .separateItems(dict, refused: [:])
        }
    }

    private func saveVault(_ dict: [String: String]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try items.write(Self.vaultAccount, String(decoding: try encoder.encode(dict), as: UTF8.self))
    }

    private static func decode(_ text: String) throws -> [String: String] {
        guard let dict = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)) else { throw SecretError.damaged }
        return dict
    }
}

/// Secrets in one 0600 JSON file. Used only by the sandbox and tests.
public final class FileSecretStore: SecretStore, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    public init(url: URL) { self.url = url }

    private func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func save(_ dict: [String: String]) throws {
        let data = try JSONEncoder().encode(dict)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func get(_ key: String) throws -> String? { lock.withLock { load()[key] } }

    public func set(_ key: String, _ value: String) throws {
        try lock.withLock { var d = load(); d[key] = value; try save(d) }
    }

    public func delete(_ key: String) throws {
        try lock.withLock { var d = load(); d.removeValue(forKey: key); try save(d) }
    }
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var dict: [String: String]
    private let lock = NSLock()
    public init(_ dict: [String: String] = [:]) { self.dict = dict }
    public func get(_ key: String) throws -> String? { lock.withLock { dict[key] } }
    public func set(_ key: String, _ value: String) throws { lock.withLock { dict[key] = value } }
    public func delete(_ key: String) throws { _ = lock.withLock { dict.removeValue(forKey: key) } }
}

// MARK: - Data document

/// Non-secret data in `~/Library/Application Support/Bubble Zip/state.json`
/// (outside the app bundle, so updates keep it), readable only by the user.
public final class DataStore: @unchecked Sendable {
    public let directory: URL
    public var fileURL: URL { directory.appendingPathComponent("state.json") }
    public var rulesDirectory: URL { directory.appendingPathComponent("rules", isDirectory: true) }

    public init(directory: URL) { self.directory = directory }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bubble Zip", isDirectory: true)
    }

    public func load() throws -> AppData? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .deferredToDate
        return try dec.decode(AppData.self, from: data)
    }

    public func save(_ appData: AppData) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .deferredToDate
        try enc.encode(appData).write(to: fileURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// Moves a damaged document aside so the app can start clean.
    public func quarantineDamagedFile() {
        let dst = directory.appendingPathComponent("state.damaged-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: fileURL, to: dst)
    }
}

// MARK: - Secret fields of the document

/// Keeps the secret parts of proxies (address, user name) out of
/// `state.json`: they go to the secret store, and the file gets empty values.
/// So no program that can read the user's files — an AI agent included —
/// learns them from disk.
/// The keychain is looked up through HOME. An app opened by the installer can
/// inherit root's HOME, and then the user's login keychain is not found.
public enum UserHome {
    /// Points HOME at the home folder of the user the app runs as. Call before the first keychain access.
    public static func repair() {
        guard let home = getpwuid(getuid())?.pointee.pw_dir.map({ String(cString: $0) }),
              let value = corrected(current: getenv("HOME").map { String(cString: $0) }, account: home) else { return }
        setenv("HOME", value, 1)
    }

    /// The value HOME must get, nil when it is right already.
    static func corrected(current: String?, account: String) -> String? {
        account.isEmpty || current == account ? nil : account
    }
}

public enum SecretFields {
    struct Endpoint: Codable, Equatable { var host: String; var username: String? }

    static func key(_ p: ProxyConnection) -> String { "proxy-endpoint-\(p.id.uuidString)" }

    /// The document as it is written to disk. Secrets are saved on the way.
    public static func strip(_ data: AppData, secrets: SecretStore) throws -> AppData {
        var copy = data
        for i in copy.proxies.indices {
            let p = copy.proxies[i]
            guard !p.host.isEmpty else { continue }
            let value = String(decoding: try JSONEncoder().encode(Endpoint(host: p.host, username: p.username)), as: UTF8.self)
            if (try? secrets.get(key(p))) != value { try secrets.set(key(p), value) }
            copy.proxies[i].host = ""
            copy.proxies[i].username = nil
        }
        return copy
    }

    /// Fills the secret parts back in after loading.
    public static func hydrate(_ data: inout AppData, secrets: SecretStore) {
        for i in data.proxies.indices where data.proxies[i].host.isEmpty {
            guard let text = (try? secrets.get(key(data.proxies[i]))) ?? nil,
                  let e = try? JSONDecoder().decode(Endpoint.self, from: Data(text.utf8)) else { continue }
            data.proxies[i].host = e.host
            data.proxies[i].username = e.username
        }
    }

    /// Throws when a connection this mode uses has lost its saved part. A config
    /// built without it has an empty address and takes the internet down.
    public static func check(_ data: AppData, mode: RoutingMode, secrets: SecretStore) throws {
        func saved(_ key: String) throws -> Bool {
            do { return try secrets.get(key) != nil } catch { throw SecretError.unreadable }
        }
        if mode != .vpn, let p = data.activeProxy {
            if p.host.isEmpty {
                _ = try saved(key(p))
                throw SecretError.missing(p.name)
            }
            if p.hasPassword, try !saved(p.secretKey) { throw SecretError.missing(p.name) }
        }
        if mode != .proxy, let vpn = data.activeVPN, !vpn.supportedServers.isEmpty,
           try !saved(vpn.outboundsSecretKey) { throw SecretError.missing(vpn.name) }
    }

    public static func remove(_ p: ProxyConnection, secrets: SecretStore) {
        try? secrets.delete(key(p))
    }
}
