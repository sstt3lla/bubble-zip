import Foundation
import Testing
@testable import BubbleZipCore

/// The Swift port must build exactly the config the kit's Python script builds.
@Suite struct KitParityTests {
    let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!

    func python() -> String? {
        ["/usr/bin/python3", "/opt/homebrew/bin/python3"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs build-config.py in a temp dir with fake rule files and secrets.
    func runPython(mode: String, routes: URL, proxies: URL, out: URL) throws -> JSONValue {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: python()!)
        p.arguments = ["-I", fixtures.appendingPathComponent("build-config.py").path,
                       "--routes", routes.path, "--proxies", proxies.path,
                       "--out-dir", out.path, "--mode", mode, "--no-check"]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        try p.run(); p.waitUntilExit()
        let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(p.terminationStatus == 0, "python failed: \(msg)")
        let name = mode == "tun" ? "config.json" : "config-test.json"
        return try JSONValue.parse(Data(contentsOf: out.appendingPathComponent(name)))
    }

    func prepare() throws -> (dir: URL, routes: URL, proxies: URL, socks: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bz-parity-\(UUID().uuidString)")
        let rules = dir.appendingPathComponent("rules")
        try FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
        let routesData = try Data(contentsOf: fixtures.appendingPathComponent("routes.json"))
        // Every rule set exists locally so nothing is downloaded.
        let routes = try JSONValue.parse(routesData)
        for tag in routes["rule_sets"]?.objectValue?.keys.sorted() ?? [] {
            try Data("x".utf8).write(to: rules.appendingPathComponent("\(tag).srs"))
        }
        let socks = dir.appendingPathComponent("socks-proxy-url.txt")
        try "socks5://alex:p@ss:w0rd@185.143.0.12:1080\n".write(to: socks, atomically: true, encoding: .utf8)
        let proxiesText = try String(contentsOf: fixtures.appendingPathComponent("proxies.json"), encoding: .utf8)
            .replacingOccurrences(of: "SOCKS_FILE", with: socks.path)
        let proxies = dir.appendingPathComponent("proxies.json")
        try proxiesText.write(to: proxies, atomically: true, encoding: .utf8)
        let routesURL = dir.appendingPathComponent("routes.json")
        try routesData.write(to: routesURL)
        return (dir, routesURL, proxies, socks)
    }

    @Test(arguments: ["tun", "test"])
    func sameConfigAsPython(mode: String) throws {
        guard python() != nil else { return }
        let env = try prepare()
        defer { try? FileManager.default.removeItem(at: env.dir) }
        let expected = try runPython(mode: mode, routes: env.routes, proxies: env.proxies, out: env.dir)

        let builder = KitConfigBuilder(rulesDir: env.dir.appendingPathComponent("rules").path)
        let proxies = try KitConfigBuilder.orderedObject(Data(contentsOf: env.proxies))
        let actual = try builder.build(routes: JSONValue.parse(Data(contentsOf: env.routes)), proxies: proxies,
                                       mode: mode == "tun" ? .tun : .test)
        if actual != expected {
            let a = String(decoding: try actual.encoded(), as: UTF8.self)
            let e = String(decoding: try expected.encoded(), as: UTF8.self)
            Issue.record("configs differ\n--- swift\n\(a)\n--- python\n\(e)")
        }
    }

    /// A config exported from app data also passes through the Python script unchanged.
    @Test func exportedAppDataMatchesPython() throws {
        guard python() != nil else { return }
        let env = try prepare()
        defer { try? FileManager.default.removeItem(at: env.dir) }
        let secrets = MemorySecretStore()
        var data = try SampleData.make(secrets: secrets)
        data.routing.appleDirect = false
        let out = try KitExporter(data: data, secrets: secrets).export(mode: .split)
        // The kit does not know the app's own keys: use kit keys only.
        var routes = out.routes
        for key in ["local_direct", "server_domains_direct", "dns_protected", "dns_by_rules", "dns_direct_suffixes"] { routes[key] = nil }
        try routes.encoded().write(to: env.routes)
        var obj: [String: JSONValue] = [:]
        for (k, v) in out.proxies { obj[k] = v }
        // Keep order: write manually.
        let body = try out.proxies.map { k, v in "\"\(k)\": \(String(decoding: try v.encoded(pretty: false), as: UTF8.self))" }
            .joined(separator: ",\n")
        try "{\n\(body)\n}".write(to: env.proxies, atomically: true, encoding: .utf8)
        for tag in out.ruleSetURLs.keys {
            try Data("x".utf8).write(to: env.dir.appendingPathComponent("rules/\(tag).srs"))
        }
        let expected = try runPython(mode: "tun", routes: env.routes, proxies: env.proxies, out: env.dir)
        let actual = try KitConfigBuilder(rulesDir: env.dir.appendingPathComponent("rules").path)
            .build(routes: routes, proxies: out.proxies, mode: .tun)
        #expect(actual == expected)
        #expect(obj.count == out.proxies.count)
    }

    @Test func slugMatchesPython() throws {
        guard let py = python() else { return }
        let names = ["Netherlands 2", "🇩🇪 Germany | Fast #1", "  --x--  ", "Очень длинное имя сервера", "ABCDEFGHIJKLMNOPQRSTUVWXYZ-tail"]
        for (i, n) in names.enumerated() {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: py)
            p.arguments = ["-I", "-c", "import re,sys\ns=re.sub(r'[^a-zA-Z0-9]+','-',sys.argv[1]).strip('-').lower()[:20]\nprint(f'vless-{sys.argv[2]}-{s}' if s else f'vless-{sys.argv[2]}')", n, "\(i + 1)"]
            let out = Pipe(); p.standardOutput = out
            try p.run(); p.waitUntilExit()
            let expected = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(LinkParser.slug(n, index: i + 1) == expected, "\(n)")
        }
    }
}

private extension KitConfigBuilder {
    /// Reads a JSON object and keeps its key order (JSONSerialization loses it),
    /// so `sing-box-proxies.json` is processed in file order like in Python.
    static func orderedObject(_ data: Data) throws -> [(String, JSONValue)] {
        let value = try JSONValue.parse(data)
        guard case .object(let dict) = value else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        // Top-level keys appear as `"key": ` at nesting depth 1.
        var order: [String] = []
        var depth = 0, inString = false, escaped = false
        var current = ""
        var lastString: String?
        for ch in text {
            if inString {
                if escaped { escaped = false; current.append(ch); continue }
                if ch == "\\" { escaped = true; current.append(ch); continue }
                if ch == "\"" { inString = false; lastString = current; continue }
                current.append(ch); continue
            }
            switch ch {
            case "\"": inString = true; current = ""
            case "{", "[": depth += 1; lastString = nil
            case "}", "]": depth -= 1; lastString = nil
            case ":":
                if depth == 1, let key = lastString,
                   let decoded = try? JSONDecoder().decode(String.self, from: Data("\"\(key)\"".utf8)) {
                    order.append(decoded)
                }
                lastString = nil
            case ",": lastString = nil
            default: break
            }
        }
        var seen = Set<String>()
        return order.compactMap { k in
            guard seen.insert(k).inserted, let v = dict[k] else { return nil }
            return (k, v)
        }
    }
}
