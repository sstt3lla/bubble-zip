import Foundation

/// The agent API's tools (also the MCP tool list). Read tools are always
/// available; changes need the matching permission in Settings → AI Agents.
public enum AgentTools {
    static func schema(_ props: [String: JSONValue] = [:], required: [String] = []) -> JSONValue {
        ["type": "object", "properties": .object(props), "required": .array(required.map(JSONValue.string)), "additionalProperties": false]
    }
    static func str(_ d: String, _ e: [String]? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": "string", "description": .string(d)]
        if let e { o["enum"] = .array(e.map(JSONValue.string)) }
        return .object(o)
    }
    static func int(_ d: String) -> JSONValue { ["type": "integer", "description": .string(d)] }
    static func bool(_ d: String) -> JSONValue { ["type": "boolean", "description": .string(d)] }
    static func list(_ d: String) -> JSONValue { ["type": "array", "items": ["type": "string"], "description": .string(d)] }

    static let routeEnum = ["proxy", "vpn", "direct", "block"]

    public static let all: [AgentTool] = [
        AgentTool(name: "get_guide", description: "How Bubble Zip works and how to work with it safely. Read it first.",
                  level: .read, schema: schema()),
        AgentTool(name: "get_status", description: "Protection status, mode, pause, issues, active proxy and VPN, permission you have.",
                  level: .read, schema: schema()),
        AgentTool(name: "list_connections", description: "Proxies and VPN subscriptions with ids, names, latency and servers. Addresses, users, passwords and links are never shown.",
                  level: .read, schema: schema()),
        AgentTool(name: "get_rules", description: "Default route, options and all rule sets in priority order with their rules (ids, match kind, values, route).",
                  level: .read, schema: schema()),
        AgentTool(name: "get_traffic", description: "Bytes and app names per route (proxy, vpn, direct) since the service started.",
                  level: .read, schema: schema()),
        AgentTool(name: "get_live_connections",
                  description: "Open connections now: process, host, port, the rule that matched and the route. The main source for building rules.",
                  level: .read, schema: schema([
                      "process": str("Only processes whose name contains this"),
                      "host": str("Only hosts that contain this"),
                      "limit": int("Maximum connections, 1–500, default 100"),
                  ])),
        AgentTool(name: "get_log", description: "Recent sing-box log lines (each connection and its route), filtered of secrets.",
                  level: .read, schema: schema([
                      "lines": int("How many lines, 1–500, default 100"),
                      "contains": str("Only lines containing this text"),
                  ])),
        AgentTool(name: "explain_route",
                  description: "Which route a connection would take and which rule decides it. Rules that depend on geosite/geoip databases are listed as possible matches.",
                  level: .read, schema: schema([
                      "process": str("Process name, for example Telegram or curl"),
                      "domain": str("Domain, for example api.example.com"),
                      "ip": str("IP address"),
                      "port": int("Destination port"),
                  ])),
        AgentTool(name: "test_connection", description: "Measures the latency of the proxy in use (others have no honest figure).",
                  level: .read, schema: schema(["proxy_id": str("Proxy id from list_connections")], required: ["proxy_id"])),

        AgentTool(name: "set_default_route", description: "Where traffic goes when no rule matches (Split mode).",
                  level: .rules, schema: schema(["route": str("Route", ["proxy", "vpn", "direct"])], required: ["route"])),
        AgentTool(name: "set_routing_options", description: "Turn “local network goes direct” and “block QUIC” on or off.",
                  level: .rules, schema: schema([
                      "local_network_direct": bool("Local network addresses bypass the proxy"),
                      "block_quic": bool("Block QUIC so browsers use HTTPS through the proxy"),
                  ])),
        AgentTool(name: "create_rule_set", description: "Create an empty rule set of the user's own. Position 1 is checked first.",
                  level: .rules, schema: schema([
                      "name": str("Short name, for example Streaming"),
                      "position": int("Priority position, 1 = first; default 1"),
                      "enabled": bool("Default true"),
                  ], required: ["name"])),
        AgentTool(name: "update_rule_set", description: "Rename, turn on or off, move, or change a preset's route.",
                  level: .rules, schema: schema([
                      "rule_set_id": str("Rule set id"), "name": str("New name"), "enabled": bool("On or off"),
                      "position": int("New priority position, 1 = first"), "route": str("Presets only: route", routeEnum),
                  ], required: ["rule_set_id"])),
        AgentTool(name: "delete_rule_set", description: "Delete a rule set and its rules. The user can undo it in Bubble Zip.",
                  level: .rules, schema: schema(["rule_set_id": str("Rule set id")], required: ["rule_set_id"]), destructive: true),
        AgentTool(name: "add_rule",
                  description: "Add a rule to one of the user's own rule sets. match=app: process names (\"^regex\" for a path pattern); website: domains (subdomains included) or geosite:name; ip: addresses or CIDR ranges or geoip:country; port: numbers.",
                  level: .rules, schema: schema([
                      "rule_set_id": str("Rule set id"), "name": str("Short name"),
                      "match": str("What the values are", ["app", "website", "ip", "port"]),
                      "values": list("Values of that kind"),
                      "only_sites": list("Optional, match=app or ip: only for these domains / geosite: / geoip: (AND)"),
                      "route": str("Where it goes", routeEnum), "position": int("Position inside the set, default last"),
                      "enabled": bool("Default true"),
                  ], required: ["rule_set_id", "match", "values", "route"])),
        AgentTool(name: "update_rule", description: "Change any field of a rule; values replace the old list.",
                  level: .rules, schema: schema([
                      "rule_id": str("Rule id"), "name": str("Name"), "match": str("Kind", ["app", "website", "ip", "port"]),
                      "values": list("New values"), "only_sites": list("New site filter"),
                      "route": str("Route", routeEnum), "enabled": bool("On or off"),
                  ], required: ["rule_id"])),
        AgentTool(name: "delete_rule", description: "Delete a rule. The user can undo it in Bubble Zip.",
                  level: .rules, schema: schema(["rule_id": str("Rule id")], required: ["rule_id"]), destructive: true),
        AgentTool(name: "move_rule", description: "Move a rule inside its set or into another own set.",
                  level: .rules, schema: schema([
                      "rule_id": str("Rule id"), "rule_set_id": str("Target set, default the same"),
                      "position": int("Position, default last"),
                  ], required: ["rule_id"])),

        AgentTool(name: "request_change", description: "Ask the user to turn protection on, pause or resume it, switch the mode, the active proxy or VPN, or the VPN server. You cannot do these yourself: the user sees the request on Bubble Zip's Home and approves or declines it. The outcome is in get_status → change_request.",
                  level: .rules, schema: schema([
                      "action": str("What to ask for", AgentChangeRequest.Action.allCases.map(\.rawValue)),
                      "reason": str("One sentence for the user: why this is needed"),
                      "mode": str("For set_mode", ["split", "proxy", "vpn"]),
                      "duration": str("For pause", ["15m", "1h", "restart", "manual"]),
                      "proxy_id": str("For use_proxy"),
                      "subscription_id": str("For use_vpn and select_server"),
                      "server_id": str("For select_server: a server id, automatic (the fastest) or cleanest (the best IP score)"),
                  ], required: ["action", "reason"])),
    ]
}

/// The built-in guide for AI agents: MCP `instructions`, `get_guide`, and
/// Settings → AI Agents → Instructions.
public enum AgentGuide {
    public static let instructions = """
    Bubble Zip routes this Mac's traffic through the user's proxy and VPN with sing-box, and its Leak Protection (pf firewall) blocks anything that would leave without them. Start with get_guide, then get_status. Build routing rules from get_live_connections and get_log, check them with explain_route, and change them with the rule tools. Secrets (passwords, links, keys, server addresses) are never given to you and appear as ‹secret:…› or ‹hidden›: do not try to obtain them in any other way.
    """

    public static let markdown = """
    # Bubble Zip — guide for AI agents

    ## What it is
    Bubble Zip sends all traffic of this Mac through a virtual interface into sing-box, which sends each connection to one **route**:
    - **proxy** — the active proxy (SOCKS5/HTTP);
    - **vpn** — the active VPN subscription (VLESS); its server is chosen automatically (the fastest or the cleanest by IP score) or pinned;
    - **direct** — no proxy;
    - **block** — the connection is refused.

    **Leak Protection** (the pf firewall) lets only sing-box reach the internet, so if a connection drops, traffic stops instead of leaking.

    **Modes:** off (protection off), split (rules decide), proxy (everything through the proxy), vpn (everything through the VPN). Rules work only in **split**.

    ## How rules are checked
    1. Fixed rules: local network goes direct (option), QUIC is blocked (option), the proxy and VPN servers themselves go direct.
    2. **Rule sets from top to bottom**, rules inside a set from top to bottom. **The first match wins.**
    3. Nothing matched → the **default route**.

    A rule has one **match kind**:
    - `app` — process names, exact (`Telegram`, `curl`). Electron apps also have `<Name> Helper` processes; add both. A value starting with `^` is a regex on the full process path (Safari's traffic comes from `com.apple.WebKit.Networking`).
    - `website` — domains; a domain also covers its subdomains. `geosite:name` uses a database (for example `geosite:openai`).
    - `ip` — addresses or CIDR ranges; `geoip:country` uses a database.
    - `port` — destination ports.
    `only_sites` narrows an app or IP rule to some domains (AND). Inside one rule, domains, IPs and databases are OR-ed; process and port must also match (AND).

    Presets from GitHub are rule sets made only of databases. Download links for new databases are not active in this build: use plain domains, IP ranges, process names and the databases already in use.

    ## Good workflow for routing tasks
    1. `get_status` — mode must be split for rules to matter; note your permission. You may edit rules in any mode: they are saved and apply when protection runs in Split.
    2. `get_rules` — see what exists; prefer editing the user's sets over creating many new ones.
    3. Ask the user to use the app or site in question, then `get_live_connections` (filter by `process` or `host`) and `get_log` (filter with `contains`) to see which processes and hosts it really uses and which rule caught them.
    4. Group what you found into a rule set with a clear name (create it at the right position: earlier sets win).
    5. Add rules; give each a short human name.
    6. Check with `explain_route` for each process/host, then look at `get_live_connections` again.
    7. Tell the user what you changed. Every change is listed in Bubble Zip (Settings → AI Agents → Activity) and can be undone there.

    ## Safety rules
    - Secrets never reach you: proxy addresses, user names and passwords, subscription links, server addresses and keys are replaced by `‹secret:…›` or `‹hidden›`. Do **not** try to get them another way: no Keychain queries, no reading Bubble Zip's or sing-box's files, no screenshots of hidden fields, no asking the user to paste them into the chat.
    - You cannot add or edit connections; ask the user to do it in the Bubble Zip window.
    - You cannot turn protection on or off, pause or resume it, or switch the mode, the active proxy or VPN, or the server. This is a safety limit, not a missing permission. When a task needs it, call `request_change` with a one-sentence reason; the user approves or declines on Bubble Zip's Home. Turning protection off cannot be requested at all, because it shows the real address to every app: only the user does it, in the Bubble Zip window. Never ask for a pause unless the user asked for it: it cuts off everything that goes through the proxy. Do not try to reach the same result another way (menus, scripts, clicking in the window).
    - Your permission is set by the user: only look / edit rules. If a tool is refused, explain what you wanted to do and let the user decide.
    - Traffic sent to the local proxy 127.0.0.1:1088 has no process name; only domain and IP rules apply to it.
    """
}
