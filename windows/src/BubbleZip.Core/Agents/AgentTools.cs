namespace BubbleZip.Core;

public enum AgentLevel { Read, Rules }

public sealed record AgentTool(string Name, string Description, AgentLevel Level, JsonValue Schema, bool Destructive = false)
{
    public JsonValue McpDefinition => JsonValue.Obj(
        ("name", Name),
        ("description", Description + (Level == AgentLevel.Read ? "" : " Needs the “Edit rules” permission in Bubble Zip.")),
        ("inputSchema", Schema),
        ("annotations", JsonValue.Obj(("readOnlyHint", Level == AgentLevel.Read), ("destructiveHint", Destructive),
            ("idempotentHint", Level == AgentLevel.Read), ("openWorldHint", false))));
}

/// <summary>The agent API's tools (also the MCP tool list). Read tools are always available; changes need
/// the matching permission in Settings → AI Agents.</summary>
public static class AgentTools
{
    static JsonValue Schema((string, JsonValue?)[]? props = null, string[]? required = null) => JsonValue.Obj(
        ("type", "object"), ("properties", JsonValue.Obj(props ?? [])), ("required", JsonValue.Strings(required ?? [])), ("additionalProperties", false));
    static JsonValue Str(string text, string[]? choices = null) =>
        JsonValue.Obj(("type", "string"), ("description", text), ("enum", choices is null ? null : JsonValue.Strings(choices)));
    static JsonValue Int(string text) => JsonValue.Obj(("type", "integer"), ("description", text));
    static JsonValue Bool(string text) => JsonValue.Obj(("type", "boolean"), ("description", text));
    static JsonValue List(string text) => JsonValue.Obj(("type", "array"), ("items", JsonValue.Obj(("type", "string"))), ("description", text));

    static readonly string[] Routes = ["proxy", "vpn", "direct", "block"];

    public static readonly AgentTool[] All =
    [
    new("get_guide", "How Bubble Zip works and how to work with it safely. Read it first.",
              AgentLevel.Read, Schema()),
    new("get_status", "Protection status, mode, pause, issues, active proxy and VPN, permission you have.",
              AgentLevel.Read, Schema()),
    new("list_connections", "Proxies and VPN subscriptions with ids, names, latency and servers. Addresses, users, passwords and links are never shown.",
              AgentLevel.Read, Schema()),
    new("get_rules", "Default route, options and all rule sets in priority order with their rules (ids, match kind, values, route).",
              AgentLevel.Read, Schema()),
    new("get_traffic", "Bytes and app names per route (proxy, vpn, direct) since the service started.",
              AgentLevel.Read, Schema()),
    new("get_live_connections",
              "Open connections now: process, host, port, the rule that matched and the route. The main source for building rules.",
              AgentLevel.Read, Schema([
                  ("process", Str("Only processes whose name contains this")),
                  ("host", Str("Only hosts that contain this")),
                  ("limit", Int("Maximum connections, 1–500, default 100")),
              ])),
    new("get_log", "Recent sing-box log lines (each connection and its route), filtered of secrets.",
              AgentLevel.Read, Schema([
                  ("lines", Int("How many lines, 1–500, default 100")),
                  ("contains", Str("Only lines containing this text")),
              ])),
    new("explain_route",
              "Which route a connection would take and which rule decides it. Rules that depend on geosite/geoip databases are listed as possible matches.",
              AgentLevel.Read, Schema([
                  ("process", Str($"Process name, for example {(Os.IsLinux ? "telegram-desktop" : "Telegram.exe")}, or its full path")),
                  ("domain", Str("Domain, for example api.example.com")),
                  ("ip", Str("IP address")),
                  ("port", Int("Destination port")),
              ])),
    new("test_connection", "Measures the latency of the proxy in use (others have no honest figure).",
              AgentLevel.Read, Schema([("proxy_id", Str("Proxy id from list_connections"))], required: ["proxy_id"])),

    new("set_default_route", "Where traffic goes when no rule matches (Split mode).",
              AgentLevel.Rules, Schema([("route", Str("Route", ["proxy", "vpn", "direct"]))], required: ["route"])),
    new("set_routing_options", "Turn “local network goes direct” and “block QUIC” on or off.",
              AgentLevel.Rules, Schema([
                  ("local_network_direct", Bool("Local network addresses bypass the proxy")),
                  ("block_quic", Bool("Block QUIC so browsers use HTTPS through the proxy")),
              ])),
    new("create_rule_set", "Create an empty rule set of the user's own. Position 1 is checked first.",
              AgentLevel.Rules, Schema([
                  ("name", Str("Short name, for example Streaming")),
                  ("position", Int("Priority position, 1 = first; default 1")),
                  ("enabled", Bool("Default true")),
              ], required: ["name"])),
    new("update_rule_set", "Rename, turn on or off, move, or change a preset's route.",
              AgentLevel.Rules, Schema([
                  ("rule_set_id", Str("Rule set id")), ("name", Str("New name")), ("enabled", Bool("On or off")),
                  ("position", Int("New priority position, 1 = first")), ("route", Str("Presets only: route", Routes)),
              ], required: ["rule_set_id"])),
    new("delete_rule_set", "Delete a rule set and its rules. The user can undo it in Bubble Zip.",
              AgentLevel.Rules, Schema([("rule_set_id", Str("Rule set id"))], required: ["rule_set_id"]), Destructive: true),
    new("add_rule",
              "Add a rule to one of the user's own rule sets. match=app: program names (\"^regex\" for a pattern of the full path); website: domains (subdomains included) or geosite:name; ip: addresses or CIDR ranges or geoip:country; port: numbers.",
              AgentLevel.Rules, Schema([
                  ("rule_set_id", Str("Rule set id")), ("name", Str("Short name")),
                  ("match", Str("What the values are", ["app", "website", "ip", "port"])),
                  ("values", List("Values of that kind")),
                  ("only_sites", List("Optional, match=app or ip: only for these domains / geosite: / geoip: (AND)")),
                  ("route", Str("Where it goes", Routes)), ("position", Int("Position inside the set, default last")),
                  ("enabled", Bool("Default true")),
              ], required: ["rule_set_id", "match", "values", "route"])),
    new("update_rule", "Change any field of a rule; values replace the old list.",
              AgentLevel.Rules, Schema([
                  ("rule_id", Str("Rule id")), ("name", Str("Name")), ("match", Str("Kind", ["app", "website", "ip", "port"])),
                  ("values", List("New values")), ("only_sites", List("New site filter")),
                  ("route", Str("Route", Routes)), ("enabled", Bool("On or off")),
              ], required: ["rule_id"])),
    new("delete_rule", "Delete a rule. The user can undo it in Bubble Zip.",
              AgentLevel.Rules, Schema([("rule_id", Str("Rule id"))], required: ["rule_id"]), Destructive: true),
    new("move_rule", "Move a rule inside its set or into another own set.",
              AgentLevel.Rules, Schema([
                  ("rule_id", Str("Rule id")), ("rule_set_id", Str("Target set, default the same")),
                  ("position", Int("Position, default last")),
              ], required: ["rule_id"])),

    new("request_change", "Ask the user to turn protection on, pause or resume it, switch the mode, the active proxy or VPN, or the VPN server. You cannot do these yourself: the user sees the request on Bubble Zip's Home and approves or declines it. The outcome is in get_status → change_request.",
              AgentLevel.Rules, Schema([
                  ("action", Str("What to ask for", [.. AgentChangeRequest.Names.Keys])),
                  ("reason", Str("One sentence for the user: why this is needed")),
                  ("mode", Str("For set_mode", ["split", "proxy", "vpn"])),
                  ("duration", Str("For pause", ["15m", "1h", "restart", "manual"])),
                  ("proxy_id", Str("For use_proxy")),
                  ("subscription_id", Str("For use_vpn and select_server")),
                  ("server_id", Str("For select_server: a server id, automatic (the fastest) or cleanest (the best IP score)")),
              ], required: ["action", "reason"])),
    ];
}

/// <summary>The built-in guide for AI agents: MCP `instructions`, `get_guide`, and Settings → AI Agents → Instructions.</summary>
public static class AgentGuide
{
    public static string Instructions => ForThisSystem(WindowsInstructions);
    public static string Markdown => ForThisSystem(WindowsMarkdown);

    static string ForThisSystem(string text) => !Os.IsLinux ? text : text
        .Replace("filters in Windows itself", "nftables rules in the kernel", StringComparison.Ordinal)
        .Replace("`Telegram.exe`, `curl.exe`", "`telegram-desktop`, `curl`", StringComparison.Ordinal)
        .Replace("""`^(?i)C:\\Program Files\\Example\\`""", "`^/opt/example/`", StringComparison.Ordinal);

    const string WindowsInstructions = """"""
        Bubble Zip routes this PC's traffic through the user's proxy and VPN with sing-box, and its Leak Protection (filters in Windows itself) blocks anything that would leave without them. Start with get_guide, then get_status. Build routing rules from get_live_connections and get_log, check them with explain_route, and change them with the rule tools. Secrets (passwords, links, keys, server addresses) are never given to you and appear as ‹secret:…› or ‹hidden›: do not try to obtain them in any other way.
        """""";

    const string WindowsMarkdown = """"""
        # Bubble Zip — guide for AI agents

        ## What it is
        Bubble Zip sends all traffic of this PC through a virtual interface into sing-box, which sends each connection to one **route**:
        - **proxy** — the active proxy (SOCKS5/HTTP);
        - **vpn** — the active VPN subscription; its server is chosen automatically (the fastest or the cleanest by IP score) or pinned;
        - **direct** — no proxy;
        - **block** — the connection is refused.

        **Leak Protection** (filters in Windows itself) lets only sing-box reach the internet, so if a connection drops, traffic stops instead of leaking.

        **Modes:** off (protection off), split (rules decide), proxy (everything through the proxy), vpn (everything through the VPN). Rules work only in **split**.

        ## How rules are checked
        1. Fixed rules: local network goes direct (option), QUIC is blocked (option), the proxy and VPN servers themselves go direct.
        2. **Rule sets from top to bottom**, rules inside a set from top to bottom. **The first match wins.**
        3. Nothing matched → the **default route**.

        A rule has one **match kind**:
        - `app` — program names, letter case ignored (`Telegram.exe`, `curl.exe`), or a full path. A value starting with `^` is a regex (Go syntax) on the full program path; for every program of a folder use for example `^(?i)C:\\Program Files\\Example\\`.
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
        - Secrets never reach you: proxy addresses, user names and passwords, subscription links, server addresses and keys are replaced by `‹secret:…›` or `‹hidden›`. Do **not** try to get them another way: no reading Bubble Zip's or sing-box's files, no screenshots of hidden fields, no asking the user to paste them into the chat.
        - You cannot add or edit connections; ask the user to do it in the Bubble Zip window.
        - You cannot turn protection on or off, pause or resume it, or switch the mode, the active proxy or VPN, or the server. This is a safety limit, not a missing permission. When a task needs it, call `request_change` with a one-sentence reason; the user approves or declines on Bubble Zip's Home. Turning protection off cannot be requested at all, because it shows the real address to every app: only the user does it, in the Bubble Zip window. Never ask for a pause unless the user asked for it: it cuts off everything that goes through the proxy. Do not try to reach the same result another way (menus, scripts, services, clicking in the window).
        - Your permission is set by the user: only look / edit rules. If a tool is refused, explain what you wanted to do and let the user decide.
        - Traffic sent to the local proxy 127.0.0.1:1088 has no process name; only domain and IP rules apply to it.
        """""";
}
