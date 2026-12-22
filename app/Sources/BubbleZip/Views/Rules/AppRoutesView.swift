import AppKit
import SwiftUI
import UniformTypeIdentifiers
import BubbleZipCore

/// The main part of Rules: every app and any website, each with its own route.
/// Picking a route is two clicks, and what goes directly stays on top.
struct AppRoutesView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = Tab.apps
    @State private var search = ""
    @State private var apps: [AppTarget] = []
    /// The order holds while the screen is open, so a row does not jump away
    /// from under the pointer right after its route changes.
    @State private var order: [String] = []
    @State private var newSite = ""
    @State private var newSiteRoute: RouteTarget?
    @State private var siteError = false

    enum Tab: Hashable { case apps, sites }

    private var routing: RoutingSettings { model.data.routing }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
            Picker("", selection: $tab) {
                Text(L("Apps")).tag(Tab.apps)
                Text(L("Websites")).tag(Tab.sites)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if model.data.mode == .proxy || model.data.mode == .vpn {
                Text(model.data.mode == .proxy
                     ? L("Proxy mode is on: everything goes through the proxy. The choices below work in Mixed mode.")
                     : L("VPN mode is on: everything goes through the VPN. The choices below work in Mixed mode."))
                    .font(Theme.Font.subheadline).foregroundStyle(Theme.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.Pad.sectionHeaderX)
            }

            switch tab {
            case .apps: appList
            case .sites: siteList
            }
        }
        .task { await load() }
        .onChange(of: model.selectedTab) { _, tab in if tab == .rules { sort() } }
        .onAppear { if model.options.sheet == "sites" { tab = .sites } }
    }

    // MARK: Apps

    private var shown: [AppTarget] {
        let byPath = Dictionary(apps.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = order.compactMap { byPath[$0] }
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? sorted : sorted.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    private var appList: some View {
        VStack(alignment: .leading, spacing: Theme.Gap.stackSm) {
            HStack(spacing: Theme.Gap.inlineMd) {
                TextField("", text: $search, prompt: Text(L("Find an app")))
                    .textFieldStyle(.roundedBorder)
                Button(L("Add App…")) { addApp() }.capsuleButton()
            }
            VStack(spacing: 0) {
                if shown.isEmpty {
                    FormRow(title: apps.isEmpty ? L("Looking for apps…") : L("No app with this name"))
                }
                LazyVStack(spacing: 0) {
                    ForEach(shown) { app in
                        if app.id != shown.first?.id { RowDivider(iconInset: true) }
                        row(app)
                    }
                }
            }
            .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
            Text(L("Direct means past the proxy and the VPN: that app sees your real IP address. The Safari choice also covers web pages shown inside other apps, because macOS loads them with the same system process."))
                .font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                .padding(.horizontal, Theme.Pad.sectionHeaderX)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ app: AppTarget) -> some View {
        let route = routing.route(for: app)
        return HStack(spacing: Theme.Gap.inlineLg) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                .resizable().frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Gap.stackXxs) {
                Text(verbatim: app.name).font(Theme.Font.body).foregroundStyle(Theme.labelPrimary)
                if route == .direct {
                    Text(Self.browsers.contains(app.name)
                         ? L("Every site you open in it sees your real IP address")
                         : L("This app sees your real IP address"))
                        .font(Theme.Font.subheadline).foregroundStyle(Theme.orange)
                } else if route == .block {
                    Text(L("No internet for this app")).font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RowPicker(selection: Binding(get: { route }, set: { model.data.routing.setRoute($0, for: app) }),
                      options: options(including: route))
                .accessibilityLabel(L("Route for \(app.name)"))
        }
        .padding(.horizontal, Theme.Pad.rowX)
        .padding(.vertical, Theme.Pad.rowY)
        .frame(minHeight: 44)
    }

    private static let browsers: Set<String> = [
        "Safari", "Google Chrome", "Firefox", "Arc", "Brave Browser", "Microsoft Edge", "Opera", "Vivaldi", "Yandex", "Chromium", "Orion", "Tor Browser",
    ]

    private func options(including current: RouteTarget) -> [(RouteTarget, String)] {
        RouteTarget.allCases
            .filter { $0 != .vpn || current == .vpn || model.data.activeVPN != nil }
            .map { ($0, model.routeTitle($0)) }
    }

    private func load() async {
        let sandbox = model.isSandbox
        let extra = model.data.settings.addedApps ?? []
        apps = await Task.detached(priority: .userInitiated) { InstalledApps.scan(sandbox: sandbox, extra: extra) }.value
        sort()
    }

    /// Direct first, then other personal choices, then the alphabet.
    private func sort() {
        let routing = routing
        var ranks: [String: Int] = [:]
        for app in apps {
            if routing.route(for: app) == .direct { ranks[app.path] = 0 }
            else { ranks[app.path] = routing.chosenRoute(for: app) != nil ? 1 : 2 }
        }
        let sorted = apps.sorted { (a: AppTarget, b: AppTarget) -> Bool in
            let ra = ranks[a.path] ?? 2, rb = ranks[b.path] ?? 2
            if ra != rb { return ra < rb }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        order = sorted.map(\.path)
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let app = InstalledApps.target(url) else { continue }
            if !apps.contains(where: { $0.path == app.path }) {
                apps.append(app)
                model.data.settings.addedApps = (model.data.settings.addedApps ?? []) + [app.path]
            }
            order.removeAll { $0 == app.path }
            order.insert(app.path, at: 0)
        }
        search = ""
    }

    // MARK: Websites

    private var siteRoute: RouteTarget { newSiteRoute ?? (model.data.activeVPN != nil ? .vpn : .direct) }

    private var siteList: some View {
        FormSection(footer: L("Works in every app and covers subdomains too. A site sent Direct sees your real IP address.")) {
            ForEach(routing.chosenSites) { rule in
                FormRow(title: rule.name, subtitle: rule.route == .direct ? L("This site sees your real IP address") : nil) {
                    HStack(spacing: Theme.Gap.inlineMd) {
                        RowPicker(selection: Binding(get: { rule.route }, set: { model.data.routing.setRoute($0, forSite: rule.name) }),
                                  options: options(including: rule.route))
                        Button { model.data.routing.removeChoice(rule.id) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).foregroundStyle(Theme.labelSecondary)
                            .help(L("Remove")).accessibilityLabel(L("Remove"))
                    }
                }
                RowDivider()
            }
            HStack(spacing: Theme.Gap.inlineMd) {
                TextField("", text: $newSite, prompt: Text(verbatim: "example.com"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addSite)
                    .onChange(of: newSite) { siteError = false }
                RowPicker(selection: Binding(get: { siteRoute }, set: { newSiteRoute = $0 }), options: options(including: siteRoute))
                Button(L("Add"), action: addSite).capsuleButton()
                    .disabled(newSite.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, Theme.Pad.rowX)
            .padding(.vertical, Theme.Pad.rowYTwoLine)
            if siteError {
                Text(L("This does not look like a site address. Type it like example.com"))
                    .font(Theme.Font.subheadline).foregroundStyle(Theme.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], Theme.Pad.rowX)
            }
        }
    }

    private func addSite() {
        if model.data.routing.setRoute(siteRoute, forSite: newSite) { newSite = "" } else { siteError = true }
    }
}

/// Finds apps the user could want to route. Reads only names inside app bundles.
enum InstalledApps {
    static func scan(sandbox: Bool, extra: [String]) -> [AppTarget] {
        let fm = FileManager.default
        let folders = sandbox ? ["/System/Applications"]
            : ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        var urls = folders.flatMap { folder in
            ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }
                .map { URL(fileURLWithPath: "\(folder)/\($0)") }
        }
        if !sandbox {
            // Some makers put their apps one folder deeper: /Applications/Adobe X/X.app.
            for name in (try? fm.contentsOfDirectory(atPath: "/Applications")) ?? [] where !name.contains(".") && name != "Utilities" {
                urls += ((try? fm.contentsOfDirectory(atPath: "/Applications/\(name)")) ?? []).filter { $0.hasSuffix(".app") }
                    .map { URL(fileURLWithPath: "/Applications/\(name)/\($0)") }
            }
            urls += ["/Applications/Safari.app", "/System/Applications/Mail.app"].map { URL(fileURLWithPath: $0) }
            urls += extra.map { URL(fileURLWithPath: $0) }
        }
        var seen = Set<String>()
        return urls.compactMap(target).filter { seen.insert($0.path).inserted && $0.name != "Bubble Zip" }
    }

    static func target(_ url: URL) -> AppTarget? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let file = url.deletingPathExtension().lastPathComponent
        let exe = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String
        return AppTarget(path: url.path, name: file, executable: exe ?? file)
    }
}
