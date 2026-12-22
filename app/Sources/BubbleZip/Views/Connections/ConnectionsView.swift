import AppKit
import SwiftUI
import BubbleZipCore

/// Tab 2. Every proxy and VPN subscription; one of each is active.
/// Row actions live in the context menu (DESIGN.md: no inline buttons).
struct ConnectionsView: View {
    @Environment(AppModel.self) private var model
    @State private var addPrompt: AddConnectionSheet.Kind?
    @State private var editingProxy: ProxyConnection?
    @State private var editingSubscription: VPNSubscription?
    @State private var unsupportedOf: VPNSubscription?

    var body: some View {
        VStack(spacing: Theme.Gap.section) {
            proxies
            subscriptions
            localProxy
        }
        .sheet(item: $addPrompt) { kind in AddConnectionSheet(kind: kind) }
        .sheet(item: $editingProxy) { p in EditProxySheet(proxy: p) }
        .sheet(item: $editingSubscription) { s in EditSubscriptionSheet(subscription: s) }
        .sheet(item: $unsupportedOf) { s in UnsupportedServersSheet(subscription: s) }
        .onAppear {
            if model.options.sheet == "add" { addPrompt = .any }
        }
    }

    // MARK: Proxies

    private var proxies: some View {
        FormSection(title: L("Proxies"), actionTitle: L("Add Proxy…"), action: { addPrompt = .proxy }) {
            if model.data.proxies.isEmpty {
                FormRow(title: L("No proxies yet"), subtitle: L("Paste a SOCKS5 or HTTP proxy address"))
            }
            ForEach(Array(model.data.proxies.enumerated()), id: \.element.id) { i, p in
                if i > 0 { RowDivider(iconInset: true) }
                proxyRow(p)
            }
        }
    }

    private func proxyRow(_ p: ProxyConnection) -> some View {
        let active = p.id == model.data.activeProxyID
        let lat = model.latencyState(forProxy: p)
        let unreachable = lat == .timeout
        let subtitle: String = !p.isEnabled ? L("Turned off") : (unreachable ? L("Not responding")
            : [p.country, p.scheme.title].compactMap { $0 }.joined(separator: " · "))
        return FormRow(title: p.name, subtitle: subtitle, icon: "filled/server",
                       tint: p.isEnabled && !unreachable ? Theme.blue : Theme.gray, dimmed: !p.isEnabled,
                       titleTag: proxyScoreTag(p)) {
            HStack(spacing: Theme.Gap.inlineMd) {
                if p.isEnabled, let lat { LatencyLabel(state: lat) }
                if !p.isEnabled { LatencyLabel(state: .custom(L("Off"), Theme.gray)) }
                if active { checkmark }
            }
        }
        .onTapGesture(count: 2) { if p.isEnabled { model.useProxy(p.id) } }
        .contextMenu {
            if !active && p.isEnabled { Button(L("Use \(p.name)")) { model.useProxy(p.id) } }
            if active { Button(L("Test Connection")) { Task { await model.testProxy(p.id) } }.disabled(!p.isEnabled) }
            Button(L("Check IP Score")) { Task { await model.checkIPScore(.proxy(p.id)) } }.disabled(!model.canCheckIPScore(.proxy(p.id)))
            Button(L("Edit…")) { editingProxy = p }
            Button(L("Copy Address")) { copy("\(p.scheme == .socks5 ? "socks5" : "http")://\(p.host):\(p.port)") }
            Divider()
            Button(p.isEnabled ? L("Turn Off") : L("Turn On")) { model.toggleProxy(p.id) }
            Button(L("Delete…"), role: .destructive) { model.confirmDeleteProxy(p) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityAction(named: L("Use")) { model.useProxy(p.id) }
    }

    /// Score of a proxy: every enabled one (gray until measured).
    private func proxyScoreTag(_ p: ProxyConnection) -> AnyView? {
        let target = AppModel.ScoreTarget.proxy(p.id)
        let report = model.ipScore(proxy: p.id)
        guard p.isEnabled || report != nil else { return nil }
        return AnyView(ScoreTagButton(key: target.key, report: report, checking: model.scoring.contains(target.key),
                                      canRecheck: model.canCheckIPScore(target)) {
            Task { await model.checkIPScore(target) }
        })
    }

    /// Score of the server the subscription uses now.
    private func vpnScoreTag(_ s: VPNSubscription) -> AnyView? {
        guard s.id == model.data.activeVPNID, let t = model.vpnScoreTarget else { return nil }
        return AnyView(ScoreTagButton(key: t.key, report: model.ipScore(subscription: s), checking: model.scoring.contains(t.key),
                                      canRecheck: model.canCheckIPScore(t)) {
            Task { await model.checkIPScore(t) }
        })
    }

    private var checkmark: some View {
        Icon("outline/check", size: 10)
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Theme.accent, in: Circle())
            .accessibilityLabel(L("Active"))
    }

    // MARK: Subscriptions

    private var subscriptions: some View {
        FormSection(title: L("VPN Subscriptions"), actionTitle: L("Add Subscription…"), action: { addPrompt = .vpn }) {
            if model.data.subscriptions.isEmpty {
                FormRow(title: L("No VPN yet"), subtitle: L("Paste a VLESS link or a subscription URL"))
            }
            ForEach(Array(model.data.subscriptions.enumerated()), id: \.element.id) { i, s in
                if i > 0 { RowDivider(iconInset: true) }
                subscriptionBlock(s)
            }
        }
    }

    @ViewBuilder
    private func subscriptionBlock(_ s: VPNSubscription) -> some View {
        let expanded = model.expandedSubscriptions.contains(s.id)
        let active = s.id == model.data.activeVPNID
        FormRow(title: s.name, subtitle: subscriptionSubtitle(s), icon: "filled/shield-lock",
                tint: s.isEnabled ? Theme.purple : Theme.gray, dimmed: !s.isEnabled,
                titleTag: vpnScoreTag(s)) {
            HStack(spacing: Theme.Gap.inlineMd) {
                if model.busy.contains("sub-\(s.id)") { ProgressView().controlSize(.small) }
                if active { checkmark }
                Chevron(down: expanded)
                    .rotationEffect(.degrees(0))
            }
        }
        .onTapGesture {
            withAnimation(.snappy(duration: 0.25)) {
                if expanded { model.expandedSubscriptions.remove(s.id) } else { model.expandedSubscriptions.insert(s.id) }
            }
        }
        .contextMenu {
            if !active && s.isEnabled { Button(L("Use \(s.name)")) { model.useVPN(s.id) } }
            if s.kind == .subscription { Button(L("Update Now")) { Task { await model.refreshSubscription(s.id) } } }
            if active, let t = model.vpnScoreTarget { Button(L("Check IP Score")) { Task { await model.checkIPScore(t) } }.disabled(!model.canCheckIPScore(t)) }
            Button(L("Edit…")) { editingSubscription = s }
            Divider()
            Button(s.isEnabled ? L("Turn Off") : L("Turn On")) { model.toggleSubscription(s.id) }
            Button(L("Delete…"), role: .destructive) { model.confirmDeleteSubscription(s) }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(expanded ? L("Collapse servers") : L("Show servers"))

        if expanded && s.isEnabled {
            RowDivider()
            serverPickerRow(s)
            if s.kind == .subscription {
                RowDivider()
                serverListRow(s)
            }
            ForEach(s.supportedServers) { server in
                // Inset only while the rows carry the mark on the left.
                RowDivider(iconInset: s.selection != .automatic)
                serverRow(server, in: s)
            }
            if !s.unsupportedServers.isEmpty {
                RowDivider()
                Button { unsupportedOf = s } label: {
                    FormRow(title: L("\(s.unsupportedServers.count) servers not supported"),
                            subtitle: unsupportedReason(s)) { Chevron() }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func subscriptionSubtitle(_ s: VPNSubscription) -> String {
        if !s.isEnabled { return L("Turned off") }
        if case .server(let id) = s.selection, let name = s.servers.first(where: { $0.id == id })?.name {
            return L("\(s.supportedServers.count) servers · pinned to \(name)")
        }
        let works = s.supportedServers.filter { model.latency[$0.id] != .timeout }.count
        var parts = [L("\(works) of \(s.servers.count) servers work")]
        if let d = s.lastUpdated { parts.append(L("updated \(Self.relative(d))")) }
        return parts.joined(separator: " · ")
    }

    private func unsupportedReason(_ s: VPNSubscription) -> String {
        let reasons = Set(s.unsupportedServers.compactMap(\.unsupportedReason))
        return reasons.count == 1 ? reasons.first! : L("sing-box cannot use them")
    }

    /// A visible way to fetch the server list now; the context menu has the same action.
    private func serverListRow(_ s: VPNSubscription) -> some View {
        FormRow(title: L("Server list"), subtitle: s.lastUpdated.map { L("Updated \(Self.relative($0))") } ?? L("Not updated yet")) {
            if model.busy.contains("sub-\(s.id)") {
                ProgressView().controlSize(.small)
            } else {
                Button(L("Update Now")) { Task { await model.refreshSubscription(s.id) } }.capsuleButton()
            }
        }
    }

    private func serverPickerRow(_ s: VPNSubscription) -> some View {
        let binding = Binding<String>(
            get: { if case .server(let id) = s.selection { return id }; return "auto" },
            set: { model.selectServer($0 == "auto" ? .automatic : .server($0), in: s.id) }
        )
        let options = [("auto", L("Automatic (fastest)"))] + s.supportedServers.map { ($0.id, $0.name) }
        let note = s.selection == .automatic ? L("The automatic choice uses the servers with a check mark") : L("Traffic goes through the chosen server")
        return FormRow(title: L("Server"), subtitle: note) { RowPicker(selection: binding, options: options) }
    }

    private func serverRow(_ server: VPNServer, in s: VPNSubscription) -> some View {
        let auto: Bool = { if case .automatic = s.selection { return true }; return false }()
        let isActiveSub = s.id == model.data.activeVPNID
        let current: Bool = {
            if case .server(let id) = s.selection { return id == server.id }
            return isActiveSub && model.currentVPNServer == server.id
        }()
        return HStack(spacing: Theme.Gap.inlineLg) {
            // One mark per mode: the chosen server on the left, or the pool on the right.
            if !auto {
                Icon("outline/check", size: 14)
                    .foregroundStyle(Theme.accent)
                    .opacity(current ? 1 : 0)
            }
            Text(server.name).font(Theme.Font.body).foregroundStyle(Theme.labelPrimary)
            if auto && !s.isAutomatic(server) {
                Text(L("Manual only")).font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
            }
            // Servers measured before keep their score (each server has its own exit address).
            if let r = model.ipScore(subscription: s, server: server.id) {
                let key = AppModel.ScoreTarget.vpn(s.id, server: server.id).key
                ScoreTagButton(key: key, report: r, checking: model.scoring.contains(key),
                               canRecheck: model.canCheckIPScore(.vpn(s.id, server: server.id)),
                               recheck: current ? { Task { await model.checkIPScore(.vpn(s.id, server: server.id)) } } : nil)
            }
            Spacer()
            if auto && current {
                HStack(spacing: 3) {
                    Icon("filled/bolt", size: 10)
                    Text(L("Fastest")).font(Theme.Font.subheadlineSemibold)
                }
                .foregroundStyle(Theme.labelPrimary)
                .padding(.horizontal, Theme.Pad.tagX)
                .padding(.vertical, Theme.Pad.tagY)
                .background(Theme.blue.opacity(0.14), in: Capsule())
            }
            if let lat = model.latency[server.id], isActiveSub { LatencyLabel(state: lat) }
            if auto {
                Toggle("", isOn: automaticBinding(server, in: s))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .help(L("Use this server in the automatic choice"))
                    .accessibilityLabel(L("Use \(server.name) in the automatic choice"))
            }
        }
        .padding(.horizontal, Theme.Pad.rowX)
        .padding(.vertical, Theme.Pad.rowY)
        .contentShape(Rectangle())
        .onTapGesture { model.selectServer(.server(server.id), in: s.id) }
        .contextMenu {
            Button(L("Use \(server.name)")) { model.selectServer(.server(server.id), in: s.id) }
            Button(L("Choose Automatically")) { model.selectServer(.automatic, in: s.id) }
            Divider()
            Toggle(L("Include in Automatic Choice"), isOn: automaticBinding(server, in: s))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private func automaticBinding(_ server: VPNServer, in s: VPNSubscription) -> Binding<Bool> {
        Binding(get: { s.isAutomatic(server) }, set: { model.setAutomatic($0, server: server, in: s.id) })
    }

    // MARK: Local proxy

    private var localProxy: some View {
        FormSection(title: L("Local Proxy")) {
            FormRow(title: L("For apps with manual proxy settings"), subtitle: L("HTTP and SOCKS5 · this Mac only")) {
                HStack(spacing: Theme.Gap.inlineMd) {
                    Text(verbatim: "127.0.0.1:\(KitExporter.mixedPort)")
                        .font(Theme.Font.mono)
                        .foregroundStyle(Theme.labelSecondary)
                        .textSelection(.enabled)
                    Button(L("Copy")) { copy("127.0.0.1:\(KitExporter.mixedPort)") }.capsuleButton()
                }
            }
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    static func relative(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        f.locale = Localizer.language.locale
        let s = Date().timeIntervalSince(d)
        if s < 60 { return L("just now") }
        return f.localizedString(for: d, relativeTo: Date())
    }
}

struct UnsupportedServersSheet: View {
    let subscription: VPNSubscription
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: L("Servers not supported"),
                      message: L("sing-box cannot connect to these servers of \(subscription.name). Ask your provider for VLESS over TCP, WebSocket or gRPC.")) {
            FormSection {
                ForEach(Array(subscription.unsupportedServers.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { RowDivider() }
                    FormRow(title: s.name, subtitle: s.unsupportedReason)
                }
            }
        } footer: {
            Spacer()
            Button(L("Done")) { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        }
    }
}

/// The common sheet layout: title, message, content, a row of buttons.
struct SheetScaffold<Content: View, Footer: View>: View {
    let title: String
    var message: String?
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Gap.stackLg) {
            VStack(alignment: .leading, spacing: Theme.Gap.inlineMd) {
                Text(title).font(Theme.Font.title2).foregroundStyle(Theme.labelPrimary)
                if let message {
                    Text(message).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
            HStack(spacing: Theme.Gap.inlineMd) { footer }
        }
        .padding(.horizontal, Theme.Pad.sheetX)
        .padding(.vertical, Theme.Pad.sheetY + 4)
        .frame(width: Theme.Size.sheetWidth)
    }
}
