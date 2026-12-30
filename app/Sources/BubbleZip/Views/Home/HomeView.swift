import SwiftUI
import BubbleZipCore

/// Tab 1. Mascot and status, routing mode, active connections, issues, traffic.
struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Theme.Gap.section) {
            HomeHeader()
            if let request = model.pendingAgentRequest {
                AgentRequestBanner(request: request)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if !model.issues.isEmpty {
                VStack(spacing: Theme.Gap.stackMd) {
                    ForEach(model.issues) { issue in
                        IssueBannerView(issue: issue, onTurnOff: { model.perform(.turnOff) },
                                        onDismiss: { model.dismissNote(issue.id) }) { model.perform(issue.action) }
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
            if model.status == .notInstalled {
                Button(L("Open Setup Assistant")) { model.openSetupWindow?() }
                    .capsuleButton(prominent: true)
                    .controlSize(.large)
            }
            ConnectionCards()
            if showsTraffic { TrafficSection() }
        }
        .animation(.smooth(duration: 0.35), value: model.issues)
        .animation(.smooth(duration: 0.35), value: model.pendingAgentRequest)
    }

    /// As in the mockups: no traffic while there is no connection.
    private var showsTraffic: Bool {
        switch model.status {
        case .noConnection, .notInstalled: false
        default: true
        }
    }
}

struct HomeHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Theme.Gap.homeHeader) {
            BubbleMascot(mood: model.palette, lively: model.selectedTab == .home)
            VStack(spacing: Theme.Gap.stackXs) {
                SwapText(text: model.headerTitle, font: Theme.Font.title, color: Theme.labelPrimary)
                SwapText(text: model.headerSubtitle, font: Theme.Font.callout, color: Theme.labelSecondary, delay: 0.04)
            }
            .accessibilityElement(children: .combine)
            ModePicker()
        }
        // No padding above and below: with 675 pt of height all of Home fits.
        .padding(.horizontal, Theme.Pad.card)
        .frame(maxWidth: .infinity)
    }
}

/// Text that changes without letting old and new glyphs mix: the old line
/// leaves at once (quick fade and blur), the new one arrives a moment later
/// with a soft blur-in and a 4 pt rise.
struct SwapText: View {
    let text: String
    let font: Font
    let color: Color
    var delay: Double = 0

    var body: some View {
        ZStack {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .id(text)
                .transition(.asymmetric(
                    insertion: .modifier(active: BlurRise(amount: 1), identity: BlurRise(amount: 0))
                        .animation(.smooth(duration: 0.32).delay(0.12 + delay)),
                    removal: .modifier(active: BlurRise(amount: -1), identity: BlurRise(amount: 0))
                        .animation(.easeIn(duration: 0.12))))
        }
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.3), value: text)
    }
}

private struct BlurRise: ViewModifier {
    /// 1 = arriving (below, blurred, clear), -1 = leaving (above, blurred, clear), 0 = in place.
    let amount: CGFloat
    func body(content: Content) -> some View {
        content
            .opacity(amount == 0 ? 1 : 0)
            .blur(radius: abs(amount) * 6)
            .offset(y: amount * 4)
    }
}

/// Off stands apart; Split / Proxy / VPN share one segmented capsule
/// (native segmented look, custom only for the per-mode icon colors).
struct ModePicker: View {
    @Environment(AppModel.self) private var model
    @Namespace private var selection

    /// The user's latest tap wins at once; the service catches up behind it.
    var selected: RoutingMode { model.requestedMode ?? model.effectiveMode }

    var body: some View {
        HStack(spacing: Theme.Gap.stackXs) {
            group([.off])
            group([.split, .proxy, .vpn])
        }
        .disabled(!model.snapshot.serviceInstalled)
    }

    private func group(_ modes: [RoutingMode]) -> some View {
        HStack(spacing: 2) {
            ForEach(modes, id: \.self) { mode in segment(mode) }
        }
        .padding(4)
        .background(Theme.fillTertiary, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.glassBorder, lineWidth: 0.5))
    }

    private func segment(_ mode: RoutingMode) -> some View {
        let isOn = selected == mode
        return Button {
            model.requestMode(mode)
        } label: {
            HStack(spacing: Theme.Gap.inlineSm) {
                ZStack {
                    if isOn && model.switchingMode {
                        ProgressView().controlSize(.mini).transition(.opacity)
                    } else {
                        Icon(icon(mode), size: 14)
                            .foregroundStyle(isOn ? tint(mode) : Theme.labelSecondary)
                            .transition(.opacity)
                    }
                }
                .frame(width: 14, height: 14)
                .animation(.easeOut(duration: 0.15), value: model.switchingMode)
                Text(mode.title)
                    .font(isOn ? Theme.Font.bodyMedium : Theme.Font.body)
                    .foregroundStyle(isOn ? Theme.labelPrimary : Theme.labelSecondary)
            }
            .padding(.horizontal, Theme.Pad.segmentX)
            .padding(.vertical, Theme.Pad.segmentY)
            .background {
                if isOn {
                    Capsule()
                        .fill(Theme.selectedSegment)
                        .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                        .matchedGeometryEffect(id: "segment-\(mode == .off ? "off" : "on")", in: selection)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.3), value: selected)
        .accessibilityLabel(L("\(mode.title) mode"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(help(mode))
    }

    func icon(_ m: RoutingMode) -> String {
        switch m {
        case .off: "outline/power"
        case .split: "outline/arrows-shuffle"
        case .proxy: "filled/server"
        case .vpn: "filled/shield-lock"
        }
    }

    func tint(_ m: RoutingMode) -> Color {
        switch m {
        case .off: Theme.red
        case .split: Theme.green
        case .proxy: Theme.blue
        case .vpn: Theme.purple
        }
    }

    func help(_ m: RoutingMode) -> String {
        switch m {
        case .off: L("Protection off: apps connect directly")
        case .split: L("Your rules decide: proxy, VPN or direct")
        case .proxy: L("Everything through the active proxy")
        case .vpn: L("Everything through the active VPN server")
        }
    }
}

struct ConnectionCards: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Gap.stackMd) {
            proxyCard
            vpnCard
        }
    }

    private var inUse: (proxy: Bool, vpn: Bool) {
        guard model.snapshot.serviceRunning else { return (false, false) }
        // On a pause only what goes through the proxy is closed.
        if model.data.pause != nil && model.data.mode == .proxy { return (false, false) }
        switch model.data.mode {
        case .off: return (false, false)
        case .proxy: return (true, false)
        case .vpn: return (false, true)
        case .split:
            let rules = KitExporter.kitRules(model.data.routing)
            let vpnUsed = model.data.routing.defaultRoute == .vpn || rules.contains { $0["outbound"] == "vpn-auto" }
            let proxyUsed = model.data.routing.defaultRoute == .proxy || rules.contains { $0["outbound"] == "isp-main" }
            return (proxyUsed, vpnUsed)
        }
    }

    @ViewBuilder private var proxyCard: some View {
        if let p = model.data.activeProxy {
            let state: LatencyState = !inUse.proxy ? .notInUse : (model.latency[p.id.uuidString] ?? .testing)
            ConnectionCard(icon: "filled/server", tint: Theme.blue, title: p.name, latency: state,
                           score: model.proxyScoreTarget.map { ScoreInfo(report: model.ipScores[$0.key], checking: model.scoring.contains($0.key)) },
                           subtitle: [p.scheme.title, p.maskedHost, p.country].compactMap { $0 }.joined(separator: " · ")) {
                model.selectedTab = .connections
            }
        } else {
            ConnectionCard(icon: "filled/server", tint: Theme.gray, title: L("Add Proxy"), latency: nil,
                           subtitle: L("SOCKS5 or HTTP proxy")) { model.selectedTab = .connections }
        }
    }

    @ViewBuilder private var vpnCard: some View {
        if let v = model.data.activeVPN {
            let mode: String = { if case .server = v.selection { return L("Manual") }; return L("Auto") }()
            let state: LatencyState = !inUse.vpn ? .notInUse : (model.latency["vpn"] ?? .testing)
            ConnectionCard(icon: "filled/shield-lock", tint: Theme.purple, title: v.name, latency: state,
                           score: model.vpnScoreTarget.map { ScoreInfo(report: model.ipScores[$0.key], checking: model.scoring.contains($0.key)) },
                           subtitle: [model.currentServerName, mode].compactMap { $0 }.joined(separator: " · "),
                           choices: model.data.subscriptions.filter(\.isEnabled).map { .init(id: $0.id, name: $0.name) },
                           chosen: v.id, choose: { model.useVPN($0) }) {
                model.selectedTab = .connections
            }
        } else {
            ConnectionCard(icon: "filled/shield-lock", tint: Theme.gray, title: L("Add VPN"), latency: nil,
                           subtitle: L("Server link or subscription")) { model.selectedTab = .connections }
        }
    }
}

struct ScoreInfo {
    var report: IPPassport.Report?
    var checking: Bool
}

struct ConnectionCard: View {
    let icon: String
    let tint: Color
    let title: String
    let latency: LatencyState?
    var score: ScoreInfo? = nil
    let subtitle: String
    /// With two or more the card gets a menu to change over without leaving Home.
    var choices: [Choice] = []
    var chosen: UUID? = nil
    var choose: (UUID) -> Void = { _ in }
    let action: () -> Void
    @State private var hover = false

    struct Choice: Identifiable {
        let id: UUID
        let name: String
    }

    var body: some View {
        card.overlay(alignment: .topTrailing) {
            if choices.count > 1 {
                Menu {
                    Picker(L("VPN"), selection: Binding(get: { chosen }, set: { if let id = $0 { choose(id) } })) {
                        ForEach(choices) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(L("Change"))
                }
                .menuStyle(.button)
                .controlSize(.small)
                .fixedSize()
                .padding(Theme.Pad.card)
                .help(L("Choose another VPN"))
            }
        }
    }

    private var card: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
                HStack {
                    IconTile(icon: icon, tint: tint, size: .md)
                    Spacer()
                    if choices.count < 2 {
                        if let score { ScoreTag(report: score.report, checking: score.checking) }
                        Icon("outline/chevron-right", size: 16).foregroundStyle(Theme.labelTertiary)
                    }
                }
                VStack(alignment: .leading, spacing: Theme.Gap.stackXxs) {
                    HStack(spacing: Theme.Gap.inlineMd) {
                        Text(title).font(Theme.Font.title3).foregroundStyle(Theme.labelPrimary).lineLimit(1)
                        if let latency { LatencyLabel(state: latency).fixedSize() }
                        if choices.count > 1, let score { ScoreTag(report: score.report, checking: score.checking).fixedSize() }
                    }
                    Text(subtitle)
                        .font(Theme.Font.subheadline)
                        .foregroundStyle(Theme.labelSecondary)
                        .lineLimit(1)
                }
            }
            .padding(Theme.Pad.card)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hover ? Theme.fillTertiary : Theme.fillQuaternary,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("\(title), \(latency.map { LatencyLabel(state: $0).text } ?? ""), \(subtitle)")
        .accessibilityHint(L("Opens Connections"))
    }
}

struct TrafficSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        FormSection(title: L("Traffic by Route")) {
            row(title: model.data.activeProxy?.name ?? L("Proxy"), icon: "filled/server", tint: Theme.blue,
                tag: KitExporter.proxyTag, subtitle: proxySubtitle)
            RowDivider(iconInset: true)
            row(title: model.data.activeVPN?.name ?? "VPN", icon: "filled/shield-lock", tint: Theme.purple,
                tag: KitExporter.vpnTag, subtitle: vpnSubtitle)
            RowDivider(iconInset: true)
            row(title: L("Direct"), icon: "filled/globe", tint: Theme.labelTertiary, tag: "direct", subtitle: directSubtitle)
        }
    }

    private func apps(_ tag: String) -> Int { model.traffic.apps[tag]?.count ?? 0 }

    /// "Everything · 31 apps", or just "Everything" when nothing was counted yet.
    private func withApps(_ base: String, _ tag: String) -> String {
        apps(tag) > 0 ? L("\(base) · \(apps(tag)) apps") : base
    }

    private var proxySubtitle: String {
        switch model.data.mode {
        case .vpn: return L("Not in use in VPN mode")
        case .proxy: return withApps(L("Everything"), KitExporter.proxyTag)
        default:
            let names = ruleNames(.proxy)
            if model.data.routing.defaultRoute == .proxy { return withApps(L("Default route"), KitExporter.proxyTag) }
            return names.isEmpty ? L("No rules") : names
        }
    }

    private var vpnSubtitle: String {
        switch model.data.mode {
        case .proxy: return L("Not in use in Proxy mode")
        case .vpn: return withApps(L("Everything"), KitExporter.vpnTag)
        default:
            if model.data.routing.defaultRoute == .vpn { return withApps(L("Default route"), KitExporter.vpnTag) }
            let names = ruleNames(.vpn)
            return names.isEmpty ? L("No rules") : names
        }
    }

    private var directSubtitle: String {
        let local = model.data.routing.localNetworkDirect ? L("local network") : ""
        guard model.data.mode == .split else { return model.data.routing.localNetworkDirect ? L("Local network only") : L("Not in use") }
        let names = ruleNames(.direct)
        return [names, local].filter { !$0.isEmpty }.joined(separator: ", ").capitalizedFirst
    }

    /// Short names of enabled rules with that route: "Telegram, SSH".
    private func ruleNames(_ route: RouteTarget) -> String {
        var names: [String] = []
        for set in model.data.routing.ruleSets where set.isEnabled {
            if let r = set.remote, r.route == route { names.append(set.name) }
            for rule in set.rules where rule.isEnabled && rule.route == route && set.remote == nil {
                let short = rule.name.components(separatedBy: CharacterSet(charactersIn: "(,")).first?
                    .trimmingCharacters(in: .whitespaces) ?? rule.name
                if !names.contains(where: { short.hasPrefix($0) || $0.hasPrefix(short) }) { names.append(short) }
            }
        }
        return names.prefix(3).joined(separator: ", ")
    }

    private func row(title: String, icon: String, tint: Color, tag: String, subtitle: String) -> some View {
        FormRow(title: title, subtitle: subtitle, icon: icon, tint: tint) {
            Text(Self.bytes(model.traffic.bytes[tag] ?? 0))
                .font(Theme.Font.body)
                .foregroundStyle(Theme.labelSecondary)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.default, value: model.traffic.bytes[tag] ?? 0)
        }
    }

    static func bytes(_ b: Int64) -> String {
        b == 0 ? L("0 KB")
            : b.formatted(ByteCountFormatStyle(style: .decimal, allowedUnits: [.kb, .mb, .gb, .tb],
                                               locale: Localizer.language.locale))
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// An AI agent asks to change protection. Agents can never do it themselves;
/// this is the only place where such a request is carried out.
struct AgentRequestBanner: View {
    let request: AgentChangeRequest
    @Environment(AppModel.self) private var model
    @State private var answering = false

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Gap.inlineLg) {
            Icon("filled/info-circle", size: 16).foregroundStyle(Theme.blue)
            VStack(alignment: .leading, spacing: Theme.Gap.stackXxs) {
                Text(L("An AI agent asks: \(request.title)")).font(Theme.Font.calloutSemibold).foregroundStyle(Theme.labelPrimary)
                Text("“\(request.reason)”").font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L("Decline")) { answer(false) }.capsuleButton().disabled(answering)
            Button(L("Approve")) { answer(true) }.capsuleButton(prominent: true).disabled(answering)
        }
        .padding(Theme.Pad.banner)
        .background(Theme.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func answer(_ yes: Bool) {
        answering = true
        Task { await model.answerAgentRequest(approve: yes); answering = false }
    }
}
