import Foundation

/// The local channel between the MCP bridge and the app: a Unix domain
/// socket in the user's own Application Support folder (mode 0600), one JSON
/// object per line each way. Connections from another user id are refused.
public enum AgentSocket {
    public static func path(sandboxDirectory: URL? = nil) -> String {
        if let dir = sandboxDirectory { return dir.appendingPathComponent("agent.sock").path }
        return DataStore.defaultDirectory.appendingPathComponent("agent.sock").path
    }

    /// The sandbox socket, as the app creates it for `--sandbox`.
    public static var sandboxPath: String {
        DataStore.defaultDirectory.deletingLastPathComponent()
            .appendingPathComponent("Bubble Zip Sandbox/data/agent.sock").path
    }

    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    /// The other side may leave at any moment. Without this, writing to it ends the whole process.
    /// False when it has already left: macOS refuses the option then, so the socket must not be used.
    static func ignoreClosedPeer(_ fd: Int32) -> Bool {
        var on: Int32 = 1
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    /// Writes everything; false when the other side is gone.
    static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                sent += n
            }
            return true
        }
    }
}

/// Server side, used by the app.
public final class AgentSocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (JSONValue) async -> JSONValue
    public let path: String
    private let handler: Handler
    private var fd: Int32 = -1
    private let lock = NSLock()
    private var running = false

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    public func start() throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0, var addr = AgentSocket.address(path) else { throw EngineError.failed("agent socket: \(String(cString: strerror(errno)))") }
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0 else { close(s); throw EngineError.failed("agent socket bind: \(String(cString: strerror(errno)))") }
        chmod(path, 0o600)
        guard listen(s, 8) == 0 else { close(s); throw EngineError.failed("agent socket listen failed") }
        lock.withLock { fd = s; running = true }
        Thread.detachNewThread { [weak self] in self?.acceptLoop(s) }
    }

    public func stop() {
        lock.withLock {
            running = false
            if fd >= 0 { close(fd); fd = -1 }
        }
        unlink(path)
    }

    private func acceptLoop(_ s: Int32) {
        while lock.withLock({ running }) {
            let c = accept(s, nil, nil)
            if c < 0 { if lock.withLock({ running }) { continue } else { return } }
            // Only processes of the same user.
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else { close(c); continue }
            guard AgentSocket.ignoreClosedPeer(c) else { close(c); continue }
            Thread.detachNewThread { [weak self] in self?.serve(c) }
        }
    }

    private func serve(_ c: Int32) {
        defer { close(c) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(c, &chunk, chunk.count)
            if n <= 0 { return }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > 4_000_000 { return }
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                let request = (try? JSONValue.parse(Data(line))) ?? ["method": "invalid"]
                let sem = DispatchSemaphore(value: 0)
                let box = ResultBox()
                let handler = self.handler
                Task {
                    box.value = await handler(request)
                    sem.signal()
                }
                sem.wait()
                var out = (try? (box.value ?? ["ok": false, "error": "no answer"]).encoded(pretty: false)) ?? Data("{}".utf8)
                out.append(0x0A)
                guard AgentSocket.writeAll(out, to: c) else { return }
            }
        }
    }
}

final class ResultBox: @unchecked Sendable { var value: JSONValue? }

/// Client side, used by the MCP bridge.
public final class AgentSocketClient {
    public let path: String
    private var fd: Int32 = -1

    public init(path: String) { self.path = path }
    deinit { if fd >= 0 { close(fd) } }

    public func connect() -> Bool {
        if fd >= 0 { return true }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0, var addr = AgentSocket.address(path) else { return false }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0, AgentSocket.ignoreClosedPeer(s) else { close(s); return false }
        fd = s
        return true
    }

    /// One request, one answer. Reconnects once if the app was restarted.
    public func send(_ request: JSONValue) throws -> JSONValue {
        for attempt in 0..<2 {
            guard connect() else { throw EngineError.failed("Bubble Zip is not running") }
            if let answer = try? roundTrip(request) { return answer }
            close(fd); fd = -1
            if attempt == 1 { break }
        }
        throw EngineError.failed("Bubble Zip did not answer")
    }

    private func roundTrip(_ request: JSONValue) throws -> JSONValue {
        var out = try request.encoded(pretty: false)
        out.append(0x0A)
        guard AgentSocket.writeAll(out, to: fd) else { throw EngineError.failed("write failed") }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while !buffer.contains(0x0A) {
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { throw EngineError.failed("connection closed") }
            buffer.append(contentsOf: chunk[0..<n])
        }
        let line = buffer[buffer.startIndex..<buffer.firstIndex(of: 0x0A)!]
        return try JSONValue.parse(Data(line))
    }
}

/// The Model Context Protocol side of the bridge (JSON-RPC 2.0 over stdio).
/// Tool definitions and the guide are known here, so `initialize` and
/// `tools/list` work even before the app answers; tool calls go to the app.
public struct MCPServer {
    public static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    public var version: String
    public var call: (JSONValue) throws -> JSONValue

    public init(version: String, call: @escaping (JSONValue) throws -> JSONValue) {
        self.version = version
        self.call = call
    }

    /// Returns the response line, or nil for notifications.
    public func handle(line: String) -> String? {
        guard let msg = try? JSONValue.parse(Data(line.utf8)) else {
            return encode(["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let method = msg["method"]?.stringValue else { return nil }
        let id = msg["id"]
        guard let id else { return nil }   // notification
        func ok(_ result: JSONValue) -> String? { encode(["jsonrpc": "2.0", "id": id, "result": result]) }
        switch method {
        case "initialize":
            let asked = msg["params"]?["protocolVersion"]?.stringValue ?? ""
            return ok([
                "protocolVersion": .string(Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[0]),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "bubble-zip", "title": "Bubble Zip", "version": .string(version)],
                "instructions": .string(AgentGuide.instructions),
            ])
        case "ping":
            return ok([:])
        case "tools/list":
            return ok(["tools": .array(AgentTools.all.map(\.mcpDefinition))])
        case "tools/call":
            let name = msg["params"]?["name"]?.stringValue ?? ""
            let args = msg["params"]?["arguments"] ?? [:]
            do {
                let answer = try call(["method": "call", "params": ["name": .string(name), "arguments": args]])
                if answer["ok"]?.boolValue == true {
                    let result = answer["result"] ?? [:]
                    let text = String(decoding: (try? result.encoded(pretty: true)) ?? Data(), as: UTF8.self)
                    var r: [String: JSONValue] = ["content": [["type": "text", "text": .string(text)]], "isError": false]
                    if case .object = result { r["structuredContent"] = result }
                    return ok(.object(r))
                }
                return ok(["content": [["type": "text", "text": .string(answer["error"]?.stringValue ?? "Error")]], "isError": true])
            } catch {
                return ok(["content": [["type": "text", "text": .string("\(error.localizedDescription). Open Bubble Zip and make sure Settings → AI Agents → Allow AI agents is on.")]],
                           "isError": true])
            }
        default:
            return encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": .string("Method not found: \(method)")]])
        }
    }

    func encode(_ v: JSONValue) -> String {
        String(decoding: (try? v.encoded(pretty: false)) ?? Data("{}".utf8), as: UTF8.self)
    }
}
