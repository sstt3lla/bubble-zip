import Foundation
import BubbleZipCore

/// The app's side of the agent API (MCP). Only safe data leaves through it;
/// `AgentService` builds the answers and removes secrets.
extension AppModel: AgentHost {
    var agentData: AppData { data }
    var agentPermission: AgentPermission { data.settings.agentPermission }

    func agentStatus() -> AgentStatusInfo {
        let s: String = switch status {
        case .connected: "connected"
        case .connecting: "connecting"
        case .paused: "paused"
        case .noConnection: "no_connection"
        case .off: "off"
        case .notInstalled: "not_installed"
        }
        return AgentStatusInfo(status: s, title: headerTitle, subtitle: headerSubtitle,
                               issues: issues.map { ($0.title, $0.message) },
                               serviceInstalled: snapshot.serviceInstalled, serviceRunning: snapshot.serviceRunning,
                               leakProtectionOn: snapshot.wallLoaded, appVersion: appVersion, sandbox: isSandbox)
    }

    func agentLatency(_ key: String) -> Int? {
        if case .value(let ms)? = latency[key] { return ms }
        return nil
    }

    func agentCurrentServer() -> String? { currentVPNServer }
    func agentTraffic() -> TrafficSnapshot { traffic }
    func agentLiveConnections() async -> [LiveConnection] { await engine.liveConnections() }
    func agentLog(lines: Int) async throws -> [String] { try await engine.log(lines: lines) }
    func agentRedactor() -> Redactor { Redactor.make(data: data, secrets: secrets) }

    func agentApplyRouting(_ routing: RoutingSettings, tool: String, summary: String) async {
        recordAgent(AgentActivity(tool: tool, summary: summary, routingBefore: data.routing))
        data.routing = routing
    }

    // MARK: Change requests (agents ask, the user decides)

    var agentChangeRequest: AgentChangeRequest? { agentRequest }

    func agentRequestChange(_ request: AgentChangeRequest) async -> AgentChangeRequest {
        if var old = agentRequest, old.state == .pending, !old.isExpired {
            old.state = .replaced
            recordAgent(AgentActivity(tool: "request_change", summary: L("Replaced by a newer request: \(old.title)")))
        }
        agentRequest = request
        notifier?.agentAsks(request.title, reason: request.reason)
        return request
    }

    /// The request waiting on Home, if any (expired ones disappear).
    var pendingAgentRequest: AgentChangeRequest? {
        guard let r = agentRequest, r.state == .pending, !r.isExpired else { return nil }
        return r
    }

    /// Approve or Decline on Home. Only here does protection change.
    func answerAgentRequest(approve: Bool) async {
        guard var r = pendingAgentRequest else { return }
        guard approve else {
            r.state = .declined
            agentRequest = r
            recordAgent(AgentActivity(tool: "request_change", summary: L("You declined: \(r.title)")))
            return
        }
        r.state = .approved
        agentRequest = r
        lastError = nil
        switch r.action {
        case .setMode: if let m = r.mode { requestMode(m); while modeWorker != nil { try? await Task.sleep(for: .milliseconds(100)) } }
        case .pause: if let d = r.duration { await pause(d) }
        case .resume: await resume()
        case .useProxy: if let id = r.proxyID { useProxy(id) }
        case .useVPN: if let id = r.subscriptionID { useVPN(id) }
        case .selectServer:
            if let id = r.subscriptionID, let s = r.serverID {
                selectServer(["automatic", "cleanest"].contains(s) ? .automatic : .server(s), cleanest: s == "cleanest", in: id)
            }
        }
        if let e = lastError { r.state = .failed; r.error = e; agentRequest = r }
        recordAgent(AgentActivity(tool: "request_change", summary: r.state == .failed ? L("Failed: \(r.title)") : L("You approved: \(r.title)")))
    }

    func agentTestProxy(_ id: UUID) async -> Int? {
        await testProxy(id)
        return agentLatency(id.uuidString)
    }

    func agentRecord(tool: String, summary: String) {
        recordAgent(AgentActivity(tool: tool, summary: summary))
    }

    // MARK: Activity

    var agentActivityURL: URL { store.directory.appendingPathComponent("agent-activity.json") }

    func loadAgentActivity() {
        guard let d = try? Data(contentsOf: agentActivityURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .deferredToDate
        agentActivity = (try? dec.decode([AgentActivity].self, from: d)) ?? []
    }

    func recordAgent(_ entry: AgentActivity) {
        agentActivity.insert(entry, at: 0)
        if agentActivity.count > 200 { agentActivity.removeLast(agentActivity.count - 200) }
        saveAgentActivity()
    }

    func saveAgentActivity() {
        if let d = try? JSONEncoder().encode(agentActivity) {
            try? d.write(to: agentActivityURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: agentActivityURL.path)
        }
    }

    /// Puts the rules back as they were before that agent change.
    func undoAgent(_ entry: AgentActivity) {
        guard let before = entry.routingBefore, let i = agentActivity.firstIndex(where: { $0.id == entry.id }) else { return }
        data.routing = before
        agentActivity[i].undone = true
        recordAgent(AgentActivity(tool: "undo", summary: L("You undid: \(entry.summary)")))
    }

    // MARK: Socket

    var agentSocketPath: String { store.directory.appendingPathComponent("agent.sock").path }

    func syncAgentServer() {
        if data.settings.agentsAllowed {
            guard agentServer == nil else { return }
            let service = AgentService(host: self)
            agentService = service
            let server = AgentSocketServer(path: agentSocketPath) { request in await service.handle(request) }
            do {
                try server.start()
                agentServer = server
            } catch {
                lastError = L("AI agents: \(error.localizedDescription)")
            }
        } else {
            agentServer?.stop()
            agentServer = nil
            agentService = nil
        }
    }

    /// The command that starts the MCP server, for the agent's settings.
    var mcpCommandPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/bubblezip-mcp").path
    }
}
