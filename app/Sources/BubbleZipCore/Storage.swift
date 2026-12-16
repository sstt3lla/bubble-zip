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

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let msg = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return "Keychain: \(msg)"
        }
    }
}

/// Generic passwords in the login keychain. Items created by the app are
/// trusted only for the app's own code signature, so other programs
/// (including scripts and AI agents) get a system prompt instead of the value.
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    public let service: String

    public init(service: String = "Bubble Zip") { self.service = service }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    public func get(_ key: String) throws -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw SecretError.keychain(status) }
        return String(data: data, encoding: .utf8)
    }

    public func set(_ key: String, _ value: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(key)
            q[kSecValueData as String] = data
            q[kSecAttrLabel as String] = "Bubble Zip: \(key.split(separator: "-").first ?? "secret")"
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let add = SecItemAdd(q as CFDictionary, nil)
            guard add == errSecSuccess else { throw SecretError.keychain(add) }
        } else if status != errSecSuccess {
            throw SecretError.keychain(status)
        }
    }

    public func delete(_ key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretError.keychain(status) }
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

    public static func remove(_ p: ProxyConnection, secrets: SecretStore) {
        try? secrets.delete(key(p))
    }
}
