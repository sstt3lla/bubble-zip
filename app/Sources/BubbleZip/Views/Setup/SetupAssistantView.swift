import AppKit
import SwiftUI
import BubbleZipCore

/// First launch, in the kit's safe order: connect, test without touching the
/// system, then install the service and Leak Protection.
struct SetupAssistantView: View {
    enum Step: Int, CaseIterable { case welcome, keychain, connect, check, test, install }

    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @State private var step: Step = .welcome
    @State private var forward = true

    // Connect
    @State private var link = ""
    @State private var scheme: ProxyScheme = .socks5
    @State private var name = ""
    @State private var nameEdited = false
    @State private var interval: UpdateInterval = .hour1
    @State private var preview: ConnectionPreview.State = .idle
    @State private var connectError: String?
    @State private var savedLink: String?

    // Test
    @State private var steps: [TestStep] = []
    @State private var testing = false
    @State private var testPassed = false

    // Check
    @State private var ticked: Set<String> = []
    @State private var checkErrors: [String] = []
    @State private var checked = false

    // The welcome mascot follows the pointer.
    @State private var pointer: CGPoint?
    @State private var mascotCenter: CGPoint?

    // Install
    @State private var installing = false
    @State private var installError: String?

    var body: some View {
        ZStack {
            Theme.windowBackground.ignoresSafeArea()
            WindowGlow(mood: glow).ignoresSafeArea()
            VStack(spacing: 0) {
                ZStack {
                    page
                        .id(step)
                        .transition(.asymmetric(insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                                                removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
                footer
            }
            .padding(.top, 36)
            .padding(.bottom, 20)
        }
        .frame(width: Theme.Size.setupWidth, height: Theme.Size.setupHeight)
        .coordinateSpace(.named("setup"))
        .onContinuousHover(coordinateSpace: .named("setup")) { phase in
            switch phase {
            case .active(let p): pointer = p
            case .ended: pointer = nil
            }
        }
        .onAppear {
            if let s = model.options.setupStep, let st = Step(rawValue: s) { step = st }
            if model.isSandbox, model.options.setupStep != nil, link.isEmpty {
                link = "socks5://alex:sandbox-password@185.143.0.12:1080"
            }
        }
    }

    private var glow: MoodPalette {
        switch step {
        case .welcome: .proxy
        case .keychain: .neutral
        case .install: installError == nil ? .mixed : .error
        default: .neutral
        }
    }

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome: welcome
        case .keychain: keychain
        case .connect: connect
        case .check: check
        case .test: test
        case .install: install
        }
    }

    /// The pointer's direction from the mascot, stronger the farther it is (full at 200 pt).
    private var mascotLook: CGSize? {
        guard let p = pointer, let c = mascotCenter else { return nil }
        let dx = p.x - c.x, dy = p.y - c.y
        let dist = max(hypot(dx, dy), 1)
        let strength = min(dist / 200, 1)
        return CGSize(width: dx / dist * strength, height: dy / dist * strength)
    }

    private func go(_ s: Step) {
        forward = s.rawValue > step.rawValue
        withAnimation(.smooth(duration: 0.35)) { step = s }
    }

    // MARK: Pages

    private var welcome: some View {
        VStack(spacing: Theme.Gap.stackLg) {
            BubbleMascot(mood: .proxy, size: 88, look: mascotLook)
                .onGeometryChange(for: CGPoint.self) { proxy in
                    let f = proxy.frame(in: .named("setup"))
                    return CGPoint(x: f.midX, y: f.midY)
                } action: { mascotCenter = $0 }
            title(L("Welcome to Bubble Zip"),
                  L("Send your Mac’s traffic through your own proxy — and make sure nothing leaks if it drops."))
            LanguageSwitch()
            FormSection {
                FormRow(title: L("Everything through your proxy"), subtitle: L("No per-app setup: browsers, apps and Terminal all follow"),
                        icon: "filled/server", tint: Theme.blue)
                RowDivider(iconInset: true)
                FormRow(title: L("VPN where it helps"), subtitle: L("Send the apps and sites you choose through your VPN subscription"),
                        icon: "filled/shield-lock", tint: Theme.purple)
                RowDivider(iconInset: true)
                FormRow(title: L("Leak Protection"), subtitle: L("If the connection drops, traffic stops too — your home IP stays hidden"),
                        icon: "filled/lock", tint: Theme.green)
            }
        }
        .padding(.horizontal, Theme.Pad.setupX)
    }

    /// Before the first Keychain prompt: shows the alert and the button to press.
    private var keychain: some View {
        VStack(spacing: Theme.Gap.stackLg) {
            title(L("macOS Will Ask for Your Password"),
                  L("Bubble Zip keeps your proxy passwords in the Keychain. When this alert appears, choose Always Allow, or macOS asks again every time."))
            KeychainPromptIllustration()
            Text(L("After an update macOS asks once more. Choose Always Allow again."))
                .font(Theme.Font.subheadline)
                .foregroundStyle(Theme.labelSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, Theme.Pad.setupX)
    }

    private var connect: some View {
        VStack(spacing: Theme.Gap.stackLg) {
            IconTile(icon: "filled/server", tint: Theme.blue, size: .md)
            title(L("Add Your First Connection"), L("Paste your proxy as the provider gave it, a VLESS link or a subscription link (a Happ link works too)."))
            if let kit = kitWithConnections, !kitImported {
                IssueBannerView(issue: Issue(id: "kit", severity: .info, title: L("Your Bubble Zip kit is on this Mac"),
                                             message: L("Import its proxy and VPN subscription instead of pasting them again."),
                                             actionTitle: L("Import"))) {
                    Task {
                        await model.importKit(kit)
                        kitImported = true
                        if model.data.activeProxy != nil || model.data.activeVPN != nil { go(.check) }
                    }
                }
            }
            LinkField(text: $link, prompt: "user:password@host:port")
            ConnectionPreview(link: link, scheme: $scheme, name: $name, nameEdited: $nameEdited, interval: $interval, state: $preview, showInterval: false)
            Text(connectError ?? L("Stored in the Keychain. You can add more proxies and VPN subscriptions later."))
                .font(Theme.Font.subheadline)
                .foregroundStyle(connectError == nil ? Theme.labelSecondary : Theme.red)
        }
        .padding(.horizontal, Theme.Pad.setupX)
        .task { if model.compatibility.isEmpty { await model.checkCompatibility() } }
    }

    @State private var kitImported = false

    private var kitWithConnections: KitInstall? {
        for f in model.compatibility { if case .kit(let k) = f.kind, k.hasConnections { return k } }
        return nil
    }

    private var check: some View {
        VStack(spacing: Theme.Gap.stackLg) {
            IconTile(icon: "filled/shield-check", tint: Theme.blue, size: .md)
            title(L("Check This Mac"), L("Other VPNs, proxies and sing-box get in the way. Tick what Bubble Zip should fix; nothing changes until you continue."))
            ScrollView {
                VStack(spacing: Theme.Gap.stackMd) {
                    if model.busy.contains("compat") && !checked {
                        ProgressView().controlSize(.small).padding()
                    } else {
                        CompatibilityList(findings: model.compatibility, ticked: $ticked)
                    }
                    ForEach(checkErrors, id: \.self) { Text($0).font(Theme.Font.callout).foregroundStyle(Theme.red) }
                    if checked, !model.compatibilityBlockers.isEmpty {
                        Text(L("Bubble Zip cannot turn on while these remain: \(model.compatibilityBlockers.map(\.title).joined(separator: "; "))."))
                            .font(Theme.Font.callout).foregroundStyle(Theme.red)
                    }
                }
            }
            .frame(maxHeight: 300)
        }
        .padding(.horizontal, Theme.Pad.setupX)
        .task {
            await model.checkCompatibility()
            ticked = CompatibilityList.defaultTicks(model.compatibility)
            checked = true
        }
    }

    private func runChecks() async {
        checkErrors = await model.applyFixes(model.compatibility.filter { ticked.contains($0.id) })
        ticked = CompatibilityList.defaultTicks(model.compatibility)
        if checkErrors.isEmpty && model.compatibilityBlockers.isEmpty { steps = []; go(.test) }
    }

    private var test: some View {
        VStack(spacing: Theme.Gap.stackLg) {
            IconTile(icon: "outline/refresh", tint: Theme.blue, size: .md)
            title(L("Testing Without Changing Your Mac"), L("Only a local test port is opened. If something is wrong, we stop here."))
            FormSection {
                ForEach(Array(steps.enumerated()), id: \.element.id) { i, s in
                    if i > 0 { RowDivider(iconInset: true) }
                    testRow(s)
                }
            }
            .animation(.smooth, value: steps)
        }
        .padding(.horizontal, Theme.Pad.setupX)
        .task { if steps.isEmpty || !testPassed { await runTest() } }
    }

    private var install: some View {
        VStack(spacing: Theme.Gap.stackLg) {
            BubbleMascot(mood: installError == nil ? .mixed : .error, size: 88)
            title(L("Turn On Protection"), L("macOS asks for your password once to install the background service."))
            FormSection {
                ForEach(Array([L("Installs a protected background service"), L("Turns on Leak Protection"),
                               L("Sets encrypted DNS (1.1.1.1)"), L("Checks that nothing leaves without the proxy")].enumerated()), id: \.offset) { i, t in
                    if i > 0 { RowDivider(iconInset: true) }
                    FormRow(title: t) { EmptyView() }
                        .overlay(alignment: .leading) { EmptyView() }
                        .modifier(LeadingIcon(icon: "filled/circle-check", tint: Theme.green))
                }
            }
            if let installError {
                IssueBannerView(issue: Issue(id: "install", severity: .danger, title: L("Installation didn’t finish"),
                                             message: installError + "\n" + L("If there is no internet now, that is the wall hiding your address. Try again, go back and choose another proxy, or turn protection off."),
                                             actionTitle: nil, offersTurnOff: true),
                                onTurnOff: { model.confirmTurnOff(evenIfOff: true) }) {}
            } else {
                IssueBannerView(issue: Issue(id: "drop", severity: .info, title: L("Your internet drops for a few seconds"),
                                             message: L("The wall goes up first, then the proxy is checked. If the proxy does not answer, the internet stays closed and your address stays hidden."),
                                             actionTitle: nil)) {}
            }
        }
        .padding(.horizontal, Theme.Pad.setupX)
    }

    private func title(_ t: String, _ sub: String) -> some View {
        VStack(spacing: Theme.Gap.inlineMd) {
            Text(t).font(Theme.Font.largeTitle).foregroundStyle(Theme.labelPrimary)
            Text(sub).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func testRow(_ s: TestStep) -> some View {
        let (icon, tint, detail): (String?, Color, String?) = switch s.state {
        case .passed(let d): ("filled/circle-check", Theme.green, d)
        case .failed(let m): ("filled/circle-x", Theme.red, m)
        case .skipped: ("filled/circle-check", Theme.gray, L("Skipped"))
        case .running, .pending: (nil, Theme.gray, nil)
        }
        return HStack(spacing: Theme.Gap.inlineLg) {
            ZStack {
                if let icon { IconTile(icon: icon, tint: tint) }
                else {
                    RoundedRectangle(cornerRadius: Theme.Radius.field).fill(Theme.fillSecondary).frame(width: 22, height: 22)
                    if s.state == .running { ProgressView().controlSize(.mini) }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title)
                    .font(Theme.Font.body)
                    .foregroundStyle(s.state == .pending ? Theme.labelTertiary : Theme.labelPrimary)
                if let detail, s.kind == .addressChanges || isFailed(s) || s.state == .skipped {
                    Text(detail).font(Theme.Font.subheadline)
                        .foregroundStyle(isFailed(s) ? Theme.red : Theme.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if case .passed(let d?) = s.state, s.kind == .proxyResponds {
                Text(d).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
            }
        }
        .padding(.horizontal, Theme.Pad.rowX)
        .padding(.vertical, Theme.Pad.rowYTwoLine)
    }

    private func isFailed(_ s: TestStep) -> Bool { if case .failed = s.state { return true }; return false }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.Gap.inlineMd) {
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { s in
                    Circle().fill(s == step ? Theme.accent : Theme.fillPrimary).frame(width: 7, height: 7)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(L("Step \(step.rawValue + 1) of \(Step.allCases.count)"))
            Spacer()
            if step != .welcome {
                Button(L("Back")) { go(Step(rawValue: step.rawValue - 1)!) }
                    .capsuleButton().controlSize(.large)
                    .disabled(installing || testing)
            }
            primaryButton.controlSize(.large)
        }
        .padding(.horizontal, 22)
    }

    @ViewBuilder private var primaryButton: some View {
        switch step {
        case .welcome:
            Button(L("Continue")) { go(.keychain) }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        case .keychain:
            Button(L("Continue")) { go(.connect) }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        case .connect:
            Button(L("Continue")) { Task { await saveConnection() } }
                .capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
                .disabled(!connectReady)
        case .check:
            let anyTicked = model.compatibility.contains { ticked.contains($0.id) }
            Button {
                Task { await runChecks() }
            } label: {
                if model.busy.contains("compat") { HStack(spacing: 6) { ProgressView().controlSize(.small); Text(L("Checking…")) } }
                else { Text(anyTicked ? L("Fix and Continue") : L("Continue")) }
            }
            .capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
            .disabled(model.busy.contains("compat") || !checked)
        case .test:
            if testing {
                Button(L("Continue")) {}.capsuleButton(prominent: true).disabled(true)
            } else if testPassed {
                Button(L("Continue")) { go(.install) }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
            } else {
                Button(L("Try Again")) { Task { await runTest() } }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
            }
        case .install:
            Button {
                Task { await runInstall() }
            } label: {
                if installing { HStack(spacing: 6) { ProgressView().controlSize(.small); Text(L("Installing…")) } }
                else { Text(installError == nil ? L("Install & Turn On") : L("Try Again")) }
            }
            .capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
            .disabled(installing)
        }
    }

    private var connectReady: Bool {
        if link.isEmpty, model.data.activeProxy != nil || model.data.activeVPN != nil { return true }
        return switch LinkParser.detect(link, proxyScheme: scheme) {
        case .proxy: true
        case .vless(let s): s.outbound != nil
        case .subscription: if case .loaded(let l) = preview { l.servers.contains(where: \.isSupported) } else { false }
        case .invalid: false
        }
    }

    // MARK: Actions

    private func saveConnection() async {
        connectError = nil
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if savedLink == "\(scheme.rawValue) \(trimmed)" || (trimmed.isEmpty && (model.data.activeProxy != nil || model.data.activeVPN != nil)) {
            go(.check); return
        }
        do {
            switch LinkParser.detect(trimmed, proxyScheme: scheme) {
            case .proxy(let d):
                try model.addProxy(d, name: name, makeActive: true)
                model.data.routing.defaultRoute = .proxy
            case .vless, .subscription:
                var pre: (servers: [VPNServer], outbounds: [String: JSONValue])?
                if case .loaded(let l) = preview { pre = (l.servers, l.outbounds) }
                let sub = try await model.addSubscription(link: trimmed, name: name, interval: interval, preloaded: pre)
                model.useVPN(sub.id)
                if model.data.activeProxy == nil { model.data.routing.defaultRoute = .vpn }
            case .invalid(let why):
                connectError = why; return
            }
            savedLink = "\(scheme.rawValue) \(trimmed)"
            steps = []
            testPassed = false
            go(.check)
        } catch {
            connectError = error.localizedDescription
        }
    }

    private func runTest() async {
        testing = true
        testPassed = false
        let hasVPN = model.data.activeVPN != nil
        steps = [TestStep(kind: .proxyResponds), TestStep(kind: .addressChanges), TestStep(kind: .encryptedDNS)]
        do {
            let mode: RoutingMode = model.data.activeProxy == nil ? .vpn : .mixed
            let config = try await model.buildConfig(mode: mode, test: true)
            let ok = await model.engine.runSafeTest(config: config, hasVPN: hasVPN) { step in
                Task { @MainActor in
                    if let i = steps.firstIndex(where: { $0.kind == step.kind }) { steps[i] = step }
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
            testPassed = ok
        } catch {
            steps[0].state = .failed(error.localizedDescription)
        }
        testing = false
    }

    private func runInstall() async {
        installing = true
        installError = nil
        let err = await model.installService()
        installing = false
        if let err {
            installError = err
            return
        }
        model.selectedTab = .home
        openWindow(id: "main")
        dismissWindow(id: "setup")
    }
}

private struct LeadingIcon: ViewModifier {
    let icon: String
    let tint: Color
    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            IconTile(icon: icon, tint: tint).padding(.leading, Theme.Pad.rowX)
            content.padding(.leading, -2)
        }
    }
}
