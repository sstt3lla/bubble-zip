import AppKit
import SwiftUI
import UniformTypeIdentifiers
import BubbleZipCore

/// The apps and websites the user sent another way, and nothing else: whatever has no
/// row here follows the rule sets and the default route.
struct AppRoutesView: View {
    @Environment(AppModel.self) private var model
    @State private var addingApps = false
    @State private var addingSite = false

    private var choices: [Rule] { model.data.routing.choices }

    var body: some View {
        FormSection(title: L("Apps and Websites"),
                    footer: L("Checked before the rule sets. A website works in every app and covers its subdomains. The Safari choice also covers web pages shown inside other apps, because macOS loads them with the same system process.")) {
            ForEach(choices) { rule in
                row(rule)
                RowDivider(iconInset: true)
            }
            FormRow(title: choices.isEmpty ? L("Nothing chosen yet") : "") {
                HStack(spacing: Theme.Gap.inlineMd) {
                    Button(L("Add App…")) { addingApps = true }.capsuleButton()
                    Button(L("Add Website…")) { addingSite = true }.capsuleButton()
                }
            }
        }
        .sheet(isPresented: $addingApps) { AddAppsSheet() }
        .sheet(isPresented: $addingSite) { AddWebsiteSheet() }
        .onAppear {
            if model.options.sheet == "add-app" { addingApps = true }
            if model.options.sheet == "add-site" { addingSite = true }
        }
    }

    private func row(_ rule: Rule) -> some View {
        HStack(spacing: Theme.Gap.inlineLg) {
            if let path = rule.values.first.flatMap(AppTarget.path(ofValue:)), rule.kind == .app {
                AppIconImage(path: path)
            } else {
                IconTile(icon: rule.kind == .app ? "filled/apps" : "filled/globe", tint: Theme.blue)
            }
            VStack(alignment: .leading, spacing: Theme.Gap.stackXxs) {
                Text(verbatim: rule.name).font(Theme.Font.body).foregroundStyle(Theme.labelPrimary).lineLimit(1)
                if rule.route == .direct {
                    Text(directNote(rule)).font(Theme.Font.subheadline).foregroundStyle(Theme.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RowPicker(selection: Binding(get: { rule.route }, set: { model.data.routing.setRoute($0, forChoice: rule.id) }),
                      options: model.routeOptions(including: rule.route))
                .accessibilityLabel(L("Route for \(rule.name)"))
            Button { model.data.routing.removeChoice(rule.id) } label: { Icon("outline/x", size: 14) }
                .buttonStyle(.plain).foregroundStyle(Theme.labelSecondary)
                .help(L("Remove")).accessibilityLabel(L("Remove"))
        }
        .padding(.horizontal, Theme.Pad.rowX)
        .padding(.vertical, Theme.Pad.rowY)
        .frame(minHeight: 40)
    }

    private func directNote(_ rule: Rule) -> String {
        guard rule.kind == .app else { return L("This site sees your real IP address") }
        return InstalledApps.browsers.contains(rule.name)
            ? L("Every site you open in it sees your real IP address")
            : L("This app sees your real IP address")
    }
}

extension AppModel {
    /// VPN is offered only when there is one, or when it is already chosen.
    func routeOptions(including current: RouteTarget) -> [(RouteTarget, String)] {
        RouteTarget.allCases
            .filter { $0 != .vpn || current == .vpn || data.activeVPN != nil }
            .map { ($0, routeTitle($0)) }
    }

    /// What a new choice most likely means: another route than the default one.
    var suggestedRoute: RouteTarget {
        if data.routing.defaultRoute == .proxy { return data.activeVPN != nil ? .vpn : .direct }
        return .proxy
    }
}

private struct AppIconImage: View {
    let path: String
    var body: some View {
        // Safari in /Applications is a link: its own icon would carry an arrow.
        Image(nsImage: NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path))
            .resizable().frame(width: Theme.Size.iconTileSm, height: Theme.Size.iconTileSm)
            .accessibilityHidden(true)
    }
}

/// Where the new choices go, the last row of both sheets.
private struct RouteChoice: View {
    @Binding var route: RouteTarget
    @Environment(AppModel.self) private var model

    var body: some View {
        FormSection {
            FormRow(title: L("Route"), subtitle: route == .direct ? L("Direct shows your real IP address") : nil) {
                RowPicker(selection: $route, options: model.routeOptions(including: route))
            }
        }
    }
}

// MARK: - Add App

struct AddAppsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var apps: [AppTarget]?
    @State private var picked: Set<String> = []
    @State private var search = ""
    @State private var route = RouteTarget.vpn

    private var shown: [AppTarget] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let all = (apps ?? []).filter { model.data.routing.chosenRoute(for: $0) == nil }
        return q.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        SheetScaffold(title: L("Add App")) {
            VStack(spacing: Theme.Gap.stackMd) {
                TextField("", text: $search, prompt: Text(L("Find an app"))).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if shown.isEmpty {
                            FormRow(title: apps == nil ? L("Looking for apps…") : L("No app with this name")) {}
                        }
                        ForEach(shown) { app in
                            if app.id != shown.first?.id { RowDivider(iconInset: true) }
                            row(app)
                        }
                    }
                }
                .frame(height: 260)
                .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
                RouteChoice(route: $route)
            }
        } footer: {
            Button(L("Other…"), action: chooseOther).capsuleButton()
            Spacer()
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button(L("Add")) {
                var routing = model.data.routing
                for app in apps ?? [] where picked.contains(app.id) { routing.setRoute(route, for: app) }
                model.data.routing = routing
                dismiss()
            }
            .capsuleButton(prominent: true).keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
        }
        .onAppear { route = model.suggestedRoute }
        .task {
            let sandbox = model.isSandbox
            let found = await Task.detached(priority: .userInitiated) { InstalledApps.scan(sandbox: sandbox) }.value
            apps = (apps ?? []) + found.filter { app in !(apps ?? []).contains { $0.path == app.path } }
        }
    }

    private func row(_ app: AppTarget) -> some View {
        Toggle(isOn: Binding(get: { picked.contains(app.id) },
                             set: { if $0 { picked.insert(app.id) } else { picked.remove(app.id) } })) {
            HStack(spacing: Theme.Gap.inlineLg) {
                AppIconImage(path: app.path)
                Text(verbatim: app.name).font(Theme.Font.body).foregroundStyle(Theme.labelPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(TrailingCheckbox())
        .padding(.horizontal, Theme.Pad.rowX)
        .padding(.vertical, Theme.Pad.rowY)
    }

    /// An app outside the usual folders.
    private func chooseOther() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for app in panel.urls.compactMap(InstalledApps.target) {
            if apps?.contains(where: { $0.path == app.path }) != true { apps = [app] + (apps ?? []) }
            picked.insert(app.id)
        }
        search = ""
    }
}

/// The whole row is clickable, with a native checkbox at the end.
private struct TrailingCheckbox: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.Gap.inlineLg) {
            configuration.label.onTapGesture { configuration.isOn.toggle() }
            Toggle("", isOn: configuration.$isOn).labelsHidden().toggleStyle(.checkbox)
        }
    }
}

// MARK: - Add Website

struct AddWebsiteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var site = ""
    @State private var route = RouteTarget.vpn
    @State private var invalid = false

    var body: some View {
        SheetScaffold(title: L("Add Website")) {
            VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
                TextField("", text: $site, prompt: Text(verbatim: "example.com"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                    .onChange(of: site) { invalid = false }
                if invalid {
                    Text(L("This does not look like a site address. Type it like example.com"))
                        .font(Theme.Font.subheadline).foregroundStyle(Theme.red)
                }
                RouteChoice(route: $route)
            }
        } footer: {
            Spacer()
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button(L("Add"), action: add).capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
                .disabled(site.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { route = model.suggestedRoute }
    }

    private func add() {
        if model.data.routing.setRoute(route, forSite: site) { dismiss() } else { invalid = true }
    }
}

/// Finds apps the user could want to route. Reads only names inside app bundles.
enum InstalledApps {
    static let browsers: Set<String> = [
        "Safari", "Google Chrome", "Firefox", "Arc", "Brave Browser", "Microsoft Edge", "Opera", "Vivaldi", "Yandex", "Chromium", "Orion", "Tor Browser",
    ]

    static func scan(sandbox: Bool) -> [AppTarget] {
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
        }
        var seen = Set<String>()
        return urls.compactMap(target).filter { seen.insert($0.path).inserted && $0.name != "Bubble Zip" }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func target(_ url: URL) -> AppTarget? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return AppTarget(path: url.path, name: url.deletingPathExtension().lastPathComponent)
    }
}
