import Foundation
import BubbleZipCore

// bubblezip-mcp — the Bubble Zip MCP server for AI agents (stdio transport).
// The agent starts it; it forwards tool calls to the running Bubble Zip app
// over a local socket. The app decides what an agent may see and do and
// removes every secret before answering.
//
//   bubblezip-mcp [--sandbox] [--socket <path>]
//
// stdout carries only MCP messages; diagnostics go to stderr.

setvbuf(stdout, nil, _IOLBF, 0)
var args = CommandLine.arguments.dropFirst().makeIterator()
var socketPath = ProcessInfo.processInfo.environment["BZ_AGENT_SOCKET"]
var sandbox = false
while let a = args.next() {
    switch a {
    case "--sandbox": sandbox = true
    case "--socket": socketPath = args.next()
    case "--version": print("bubblezip-mcp 1"); exit(0)
    default: break
    }
}
let path = socketPath ?? (sandbox ? AgentSocket.sandboxPath : AgentSocket.path())
let client = AgentSocketClient(path: path)
var triedLaunch = false

func log(_ s: String) { FileHandle.standardError.write(Data("bubblezip-mcp: \(s)\n".utf8)) }

/// Starts Bubble Zip in the background once if it is not running.
func ensureApp() {
    guard !client.connect(), !triedLaunch, !sandbox else { return }
    triedLaunch = true
    log("Bubble Zip is not running, starting it")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-g", "-b", KitPaths.appBundleID]
    try? p.run()
    p.waitUntilExit()
    for _ in 0..<40 where !client.connect() { Thread.sleep(forTimeInterval: 0.25) }
}

let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "2.6.0"
let server = MCPServer(version: version) { request in
    ensureApp()
    return try client.send(request)
}

while let line = readLine(strippingNewline: true) {
    if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
    if let reply = server.handle(line: line) {
        print(reply)
    }
}
