import AppKit
import SwiftUI
import UniformTypeIdentifiers
import BubbleZipCore

private struct AppIconImage: View {
    let path: String
    var body: some View {
        // Safari in /Applications is a link: its own icon would carry an arrow.
        Image(nsImage: NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path))
            .resizable().frame(width: Theme.Size.iconTileSm, height: Theme.Size.iconTileSm)
            .accessibilityHidden(true)
    }
}

/// The installed apps with a search. Any number of them joins the rule being edited.
struct AppPickerSheet: View {
    /// Values the rule already has: their apps are left out.
    let existing: [String]
    var onAdd: (([AppTarget]) -> Void)?
    var onRoute: (([AppTarget], RouteTarget) -> Void)?
    @State private var running: Set<String> = []
    @State private var runningOnly = false
    @State private var route: RouteTarget = .vpn
    private var routing: Bool { onRoute != nil }
    private var selected: [AppTarget] { (apps ?? []).filter { picked.contains($0.id) } }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var apps: [AppTarget]?
    @State private var picked: Set<String> = []
    @State private var search = ""

    private var shown: [AppTarget] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let all = (apps ?? []).filter { (!runningOnly || running.contains($0.id)) && !Set($0.ruleValues).isSubset(of: existing) }
        return q.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        SheetScaffold(title: L("Add App")) {
            VStack(spacing: Theme.Gap.stackMd) {
                if routing {
                    HStack {
                        Text(L("Route"))
                        Spacer()
                        Picker(L("Route"), selection: $route) {
                            ForEach(model.appRoutes, id: \.0) { option in
                                Text(option.1).tag(option.0)
                            }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    if let note = model.routeNote(route) {
                        Text(note).font(Theme.Font.subheadline).foregroundStyle(Theme.orange)
                    }
                    if selected.contains(where: \.isSafari) {
                        Text(L("A rule covers every program inside the app. A rule for Safari also covers web pages shown inside other apps, because macOS loads them with the same system process."))
                            .font(Theme.Font.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    TextField("", text: $search, prompt: Text(L("Find an app"))).textFieldStyle(.roundedBorder)
                    Picker(L("All apps"), selection: $runningOnly) {
                        Text(L("All apps")).tag(false)
                        Text(L("Running")).tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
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
                .frame(height: routing ? 230 : 300)
                .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
            }
        } footer: {
            Button(L("Other…"), action: chooseOther).capsuleButton()
            Spacer()
            if !picked.isEmpty { Text(L("Selected: \(picked.count)")).font(Theme.Font.subheadline) }
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button(L("Add")) {
                onAdd?(selected)
                onRoute?(selected, route)
                dismiss()
            }
            .capsuleButton(prominent: true).keyboardShortcut(.defaultAction).disabled(picked.isEmpty || (routing && route != .direct && model.routeNote(route) != nil))
        }
        .task {
            if model.data.activeVPN?.supportedServers.isEmpty != false { route = .proxy }
            let sandbox = model.isSandbox
            let open = sandbox ? [] : NSWorkspace.shared.runningApplications.compactMap { app -> URL? in
                guard app.activationPolicy == .regular, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                      let url = app.bundleURL, url.pathExtension == "app" else { return nil }
                return url
            }
            let found = await Task.detached(priority: .userInitiated) { InstalledApps.scan(sandbox: sandbox) }.value
            let current = sandbox ? Array(found.prefix(2)) : open.compactMap(InstalledApps.target)
            running = Set(current.map(\.path))
            var seen = Set<String>()
            apps = ((apps ?? []) + current.sorted { $0.name < $1.name } + found).filter { seen.insert($0.path).inserted }
        }
    }

    private func row(_ app: AppTarget) -> some View {
        Toggle(isOn: Binding(get: { picked.contains(app.id) },
                             set: { if $0 { picked.insert(app.id) } else { picked.remove(app.id) } })) {
            HStack(spacing: Theme.Gap.inlineLg) {
                AppIconImage(path: app.path)
                Text(verbatim: app.name).font(Theme.Font.body).foregroundStyle(Theme.labelPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if running.contains(app.id) {
                    Text(L("Open now")).font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                }
            }
            .contentShape(Rectangle())
        }
        .help(app.path)
        .toggleStyle(CheckMarkToggleStyle())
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
        runningOnly = false
        search = ""
    }
}

/// Finds apps the user could want to route. Reads only names inside app bundles.
enum InstalledApps {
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
