import AppKit
import SwiftUI
import BubbleZipCore

/// Settings → AI Agents: the MCP connector for AI agents.
struct AgentsSection: View {
    @Environment(AppModel.self) private var model
    @State private var showConnect = false
    @State private var showGuide = false
    @State private var showActivity = false

    var body: some View {
        @Bindable var model = model
        FormSection(title: L("AI Agents"),
                    footer: L("Agents see your rules, traffic and logs, never passwords, links, keys or server addresses — Bubble Zip replaces them before answering. Agents can't turn protection on or off, pause it or switch modes and connections: they can only ask, and you approve on Home. Every change is listed in Activity and can be undone.")) {
            FormRow(title: L("Allow AI agents"), subtitle: L("Through the Bubble Zip MCP server on this Mac"),
                    icon: "outline/robot", tint: Theme.purple) {
                Toggle("", isOn: Binding(get: { model.data.settings.agentsAllowed },
                                         set: { model.data.settings.agentsAllowed = $0; model.syncAgentServer() }))
                    .labelsHidden().toggleStyle(.switch)
            }
            if model.data.settings.agentsAllowed {
                RowDivider(iconInset: true)
                FormRow(title: L("Agents can"), subtitle: L("Protection itself: only with your approval"),
                        icon: "filled/key", tint: Theme.orange) {
                    RowPicker(selection: $model.data.settings.agentPermission,
                              options: AgentPermission.allCases.map { ($0, $0.title) })
                }
                RowDivider(iconInset: true)
                FormRow(title: L("Connect an agent"), subtitle: L("Claude Code, Codex, Claude Desktop, Cursor"),
                        icon: "outline/plug-connected", tint: Theme.blue) {
                    Button(L("Set Up…")) { showConnect = true }.capsuleButton()
                }
                RowDivider(iconInset: true)
                FormRow(title: L("Instructions for agents"), subtitle: L("Built in; agents read them when they connect"),
                        icon: "filled/book", tint: Theme.teal) {
                    Button(L("Show…")) { showGuide = true }.capsuleButton()
                }
                RowDivider(iconInset: true)
                FormRow(title: L("Activity"), subtitle: model.agentActivity.isEmpty ? L("No changes by agents yet")
                        : L("Changes: \(model.agentActivity.count) · last \(ConnectionsView.relative(model.agentActivity[0].date))"),
                        icon: "outline/history", tint: Theme.gray) {
                    Button(L("Show…")) { showActivity = true }.capsuleButton()
                }
            }
        }
        .sheet(isPresented: $showConnect) { AgentConnectSheet() }
        .sheet(isPresented: $showGuide) { AgentGuideSheet() }
        .sheet(isPresented: $showActivity) { AgentActivitySheet() }
    }
}

struct AgentConnectSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var command: String { model.mcpCommandPath }
    private var args: [String] { model.isSandbox ? ["--sandbox"] : [] }

    private var snippets: [(String, String)] {
        let quoted = "\"\(command)\""
        let argList = args.map { "\"\($0)\"" }.joined(separator: ", ")
        let argsJSON = "[\(argList)]"
        return [
            ("Claude Code (Terminal)", "claude mcp add --scope user bubble-zip -- \(quoted)\(args.isEmpty ? "" : " " + args.joined(separator: " "))"),
            ("Codex (~/.codex/config.toml)", "[mcp_servers.bubble-zip]\ncommand = \(quoted)\nargs = \(argsJSON)"),
            ("Claude Desktop, Cursor and other JSON configs", """
            {
              "mcpServers": {
                "bubble-zip": { "command": \(quoted), "args": \(argsJSON) }
              }
            }
            """),
        ]
    }

    var body: some View {
        SheetScaffold(title: L("Connect an AI agent"),
                      message: L("Add Bubble Zip as an MCP server in your agent. It starts Bubble Zip if needed and reads the built-in instructions on its own.")) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
                    ForEach(snippets, id: \.0) { title, text in
                        VStack(alignment: .leading, spacing: Theme.Gap.stackXs) {
                            HStack {
                                Text(title).font(Theme.Font.headline)
                                Spacer()
                                Button(L("Copy")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(text, forType: .string)
                                }
                                .capsuleButton().controlSize(.small)
                            }
                            Text(text)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
                        }
                    }
                    Text(L("Then ask the agent, for example: “Look at which apps go through the proxy and make a rule set that sends Spotify direct.”"))
                        .font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                }
            }
            .frame(maxHeight: 360)
        } footer: {
            Spacer()
            Button(L("Done")) { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        }
    }
}

struct AgentGuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: L("Instructions for AI agents"),
                      message: L("Agents receive this guide when they connect (MCP instructions and the get_guide tool).")) {
            ScrollView {
                Text(AgentGuideSheet.render(AgentGuide.markdown))
                    .font(Theme.Font.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 360)
        } footer: {
            Spacer()
            Button(L("Done")) { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        }
    }

    static func render(_ md: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let cleaned = md.replacingOccurrences(of: "## ", with: "").replacingOccurrences(of: "# ", with: "")
        return (try? AttributedString(markdown: cleaned, options: opts)) ?? AttributedString(cleaned)
    }
}

struct AgentActivitySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: L("Agent activity"), message: L("Changes made by AI agents, newest first. Undo puts the rules back as they were before that change.")) {
            ScrollView {
                FormSection {
                    if model.agentActivity.isEmpty { FormRow(title: L("No changes yet")) }
                    ForEach(Array(model.agentActivity.enumerated()), id: \.element.id) { i, e in
                        if i > 0 { RowDivider() }
                        FormRow(title: e.summary, subtitle: "\(e.tool) · \(e.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Localizer.language.locale)))",
                                dimmed: e.undone) {
                            if e.routingBefore != nil && !e.undone {
                                Button(L("Undo")) { model.undoAgent(e) }.capsuleButton()
                            } else if e.undone {
                                Text(L("Undone")).font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 380)
        } footer: {
            Spacer()
            Button(L("Done")) { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        }
    }
}
