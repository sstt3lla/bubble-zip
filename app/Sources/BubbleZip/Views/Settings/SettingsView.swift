import AppKit
import SwiftUI
import BubbleZipCore

/// Tab 4. Startup, notifications, network helpers, updates, help, service.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showLog = false
    @State private var showTips = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: Theme.Gap.section) {
            FormSection(title: "General") {
                FormRow(title: "Open at login") {
                    Toggle("", isOn: Binding(get: { model.data.settings.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                        .labelsHidden().toggleStyle(.switch)
                }
                RowDivider()
                FormRow(title: "Show in menu bar") {
                    Toggle("", isOn: $model.data.settings.showInMenuBar).labelsHidden().toggleStyle(.switch)
                }
                RowDivider()
                FormRow(title: "Default pause length", subtitle: "Used by ⌘P in the window and the menu bar menu") {
                    RowPicker(selection: $model.data.settings.defaultPause,
                              options: PauseDuration.allCases.map { ($0, $0.title) })
                }
            }

            FormSection(title: "Notifications") {
                toggleRow("Connection problems", $model.data.settings.notifyConnectionProblems)
                RowDivider()
                toggleRow("New VPN servers", $model.data.settings.notifyNewServers)
                RowDivider()
                toggleRow("Leak Protection issues", $model.data.settings.notifyLeakProtection)
            }

            FormSection(title: "Network") {
                FormRow(title: "Router settings", subtitle: "Opening them pauses protection for 5 minutes",
                        icon: "outline/router", tint: Theme.gray) {
                    Button("Open…") { Task { await model.openRouterSettings() } }.capsuleButton()
                }
                RowDivider(iconInset: true)
                FormRow(title: "Check for DNS leaks", subtitle: "Opens a test page in your browser",
                        icon: "outline/world-www", tint: Theme.green) {
                    Button("Run Test") { model.runDNSLeakTest() }.capsuleButton()
                }
            }

            AgentsSection()

            FormSection(title: "Updates") {
                FormRow(title: "Bubble Zip \(model.appVersion)", subtitle: updateSubtitle,
                        icon: "filled/download", tint: model.release == nil ? Theme.green : Theme.blue) {
                    if model.busy.contains("update") {
                        ProgressView().controlSize(.small)
                    } else if model.release != nil {
                        Button("Install…") { model.showUpdateSheet = true }.capsuleButton(prominent: true)
                    } else {
                        Button("Check Now") { Task { await model.checkForUpdates(userInitiated: true) } }.capsuleButton()
                    }
                }
                RowDivider(iconInset: true)
                FormRow(title: "Install updates automatically", subtitle: "Connections, rules and settings are kept") {
                    Toggle("", isOn: $model.data.settings.autoInstallUpdates).labelsHidden().toggleStyle(.switch)
                }
            }

            FormSection(title: "Help") {
                FormRow(title: "Setup Assistant", subtitle: "Proxy, VPN and installation again") {
                    Button("Open…") { model.openSetupWindow?() }.capsuleButton()
                }
                RowDivider()
                FormRow(title: "Time zone and region tips", subtitle: "For apps and sites that check them") {
                    Button("Learn More") { showTips = true }.capsuleButton()
                }
                RowDivider()
                FormRow(title: "Log", subtitle: logSubtitle, icon: "filled/file-text", tint: Theme.gray) {
                    Button("Show…") { showLog = true }.capsuleButton()
                }
            }

            FormSection(title: "Service") {
                FormRow(title: model.snapshot.serviceInstalled ? "Reinstall service" : "Install service",
                        subtitle: "After a macOS or sing-box update") {
                    if model.busy.contains("install") { ProgressView().controlSize(.small) }
                    else if model.snapshot.serviceInstalled { Button("Reinstall…") { model.reinstall() }.capsuleButton() }
                    else { Button("Set Up…") { model.openSetupWindow?() }.capsuleButton() }
                }
                RowDivider()
                FormRow(title: "Uninstall Bubble Zip", subtitle: "Removes the service and Leak Protection",
                        icon: "filled/trash", tint: Theme.red) {
                    if model.busy.contains("uninstall") { ProgressView().controlSize(.small) }
                    else {
                        Button("Uninstall…") { model.uninstall() }.capsuleButton(destructive: true)
                            .disabled(!model.snapshot.serviceInstalled)
                    }
                }
            }
        }
        .sheet(isPresented: $showLog) { LogSheet() }
        .sheet(isPresented: $showTips) { TipsSheet() }
        .task { logSize = await model.engine.logSize() }
        .onChange(of: showLog) { _, open in if !open { Task { logSize = await model.engine.logSize() } } }
        .onAppear { if model.options.sheet == "log" { showLog = true } }
    }

    @State private var logSize: Int64?

    private var logSubtitle: String {
        var s = "Every connection and its route"
        if let logSize { s += " · " + TrafficSection.bytes(logSize).replacingOccurrences(of: ".0", with: "") }
        return s
    }

    private var updateSubtitle: String {
        if let r = model.release { return "Version \(r.version) is available" }
        if !model.linksActive { return "Update links arrive in the final build" }
        guard let d = model.data.settings.lastUpdateCheck else { return "Not checked yet" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let day = Calendar.current.isDateInToday(d) ? "today" : (Calendar.current.isDateInYesterday(d) ? "yesterday" : d.formatted(date: .abbreviated, time: .omitted))
        return "Up to date · checked \(day) at \(f.string(from: d))"
    }

    private func toggleRow(_ title: String, _ on: Binding<Bool>) -> some View {
        FormRow(title: title) { Toggle("", isOn: on).labelsHidden().toggleStyle(.switch) }
    }
}

// MARK: - Update

struct UpdateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Theme.Gap.stackLg) {
            HStack(alignment: .top, spacing: Theme.Gap.stackLg) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: Theme.Gap.inlineMd) {
                    Text("A new version of Bubble Zip is available").font(Theme.Font.title2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Bubble Zip \(model.release?.version ?? "") — you have \(model.appVersion). Your connections, rules and settings are kept.")
                        .font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let notes = model.release?.notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Gap.stackXs) {
                    Text("What’s New").font(Theme.Font.headline).padding(.bottom, 4)
                    ForEach(notes, id: \.self) { n in
                        Text("• \(n)").font(Theme.Font.callout).foregroundStyle(Theme.labelPrimary)
                    }
                }
                .padding(Theme.Pad.card)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
            }
            Toggle("Install updates automatically", isOn: $model.data.settings.autoInstallUpdates)
                .toggleStyle(.checkbox)
            HStack(spacing: Theme.Gap.inlineMd) {
                Button("Skip") { model.skipRelease() }
                    .buttonStyle(.plain).foregroundStyle(Theme.link).font(Theme.Font.bodyMedium)
                Spacer()
                if let p = model.updateProgress {
                    ProgressView().controlSize(.small)
                    Text(p).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                } else {
                    Button("Later") { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
                    Button("Install Update") { Task { await model.installUpdate() } }
                        .capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(Theme.Pad.sheetX)
        .frame(width: Theme.Size.sheetWidth)
    }
}

// MARK: - Log

struct LogSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [String] = []
    @State private var loading = true
    @State private var error: String?
    @State private var filter = ""
    @State private var confirmClear = false
    @State private var clearing = false

    var shown: [String] {
        filter.isEmpty ? lines : lines.filter { $0.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
            HStack {
                Text("Log").font(Theme.Font.title2)
                Spacer()
                TextField("", text: $filter, prompt: Text("Filter")).textFieldStyle(.roundedBorder).frame(width: 160)
            }
            Group {
                if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if let error { Text(error).foregroundStyle(Theme.red).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(shown.enumerated()), id: \.offset) { i, line in
                                    Text(line).font(.system(size: 10.5, design: .monospaced)).textSelection(.enabled)
                                        .lineLimit(1).truncationMode(.middle)
                                        .foregroundStyle(line.contains("ERROR") || line.contains("FATAL") ? Theme.red : Theme.labelPrimary)
                                        .id(i)
                                }
                            }
                            .padding(10)
                        }
                        .onAppear { proxy.scrollTo(shown.count - 1, anchor: .bottom) }
                    }
                    .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.section))
                }
            }
            .frame(height: 380)
            Text("Every connection is logged with its route. The log is readable only by administrators.")
                .font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
            HStack {
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(shown.joined(separator: "\n"), forType: .string)
                }.capsuleButton()
                Button("Refresh") { Task { await load() } }.capsuleButton()
                Button("Clear Log") { confirmClear = true }
                    .capsuleButton()
                    .disabled(clearing || loading || lines.isEmpty)
                Button("Done") { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Pad.sheetX)
        .frame(width: 500)
        .task { await load() }
        .confirmationDialog("Clear the log?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Log", role: .destructive) { Task { await clear() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All recorded connections are deleted. This cannot be undone. Protection keeps working.")
        }
    }

    private func clear() async {
        clearing = true
        defer { clearing = false }
        do {
            try await model.engine.clearLog()
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func load() async {
        loading = true
        do { lines = try await model.engine.log(lines: 300); error = nil } catch { self.error = error.localizedDescription }
        loading = false
    }
}

// MARK: - Tips (from the kit's docs/05)

struct TipsSheet: View {
    @Environment(\.dismiss) private var dismiss

    // Summary of the kit's docs/05 (time zone, region and language).
    private let tips: [(String, String)] = [
        ("Time zone", "System Settings → General → Date & Time: turn off automatic time zone and choose a city in the proxy’s country. Otherwise the Mac sets the zone from your location again. The menu bar clock then shows that country’s time."),
        ("Region and language", "System Settings → General → Language & Region: set the region of the proxy’s country. It decides date formats, currency and the first day of the week. Log out and in after changing the language."),
        ("Location Services", "Privacy & Security → Location Services: turn it off, or off for single apps. The Mac finds its place from nearby Wi-Fi networks; the proxy does not change that. Find My and local weather stop working without it."),
        ("AI agents", "Agents can get TZ, LANG and LC_ALL in their own settings (Claude Code: env in ~/.claude/settings.json; Codex: shell_environment_policy) as a fallback if the system zone is changed back."),
    ]

    var body: some View {
        SheetScaffold(title: "Time zone and region tips",
                      message: "A proxy changes only your address. Apps read the time zone, region and language from the Mac, and sites see them through the browser. Match them to the proxy’s country; service rules about countries still apply.") {
            VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
                ForEach(tips, id: \.0) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.0).font(Theme.Font.headline)
                        Text(t.1).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } footer: {
            Spacer()
            Button("Done") { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        }
    }
}
