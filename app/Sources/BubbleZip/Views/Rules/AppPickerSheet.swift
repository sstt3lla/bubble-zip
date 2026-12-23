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
    let onAdd: ([AppTarget]) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var apps: [AppTarget]?
    @State private var picked: Set<String> = []
    @State private var search = ""

    private var shown: [AppTarget] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let all = (apps ?? []).filter { !Set($0.ruleValues).isSubset(of: existing) }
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
                .frame(height: 300)
                .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
            }
        } footer: {
            Button(L("Other…"), action: chooseOther).capsuleButton()
            Spacer()
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button(L("Add")) {
                onAdd((apps ?? []).filter { picked.contains($0.id) })
                dismiss()
            }
            .capsuleButton(prominent: true).keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
        }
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
