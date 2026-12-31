import AppKit
import SwiftUI
import BubbleZipCore

/// Tab 4. Startup, notifications, network helpers, updates, help, service.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showLog = false
    @State private var showTips = false
    @State private var showHelp = false
    @State private var showContact = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: Theme.Gap.section) {
            FormSection(title: L("General")) {
                FormRow(title: L("Open at login"), icon: "outline/login-2", tint: Theme.green) {
                    Toggle("", isOn: Binding(get: { model.data.settings.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                        .labelsHidden().toggleStyle(.switch)
                }
                RowDivider(iconInset: true)
                FormRow(title: L("Show in menu bar"), icon: "filled/layout-navbar", tint: Theme.gray) {
                    Toggle("", isOn: $model.data.settings.showInMenuBar).labelsHidden().toggleStyle(.switch)
                }
                RowDivider(iconInset: true)
                FormRow(title: L("Default pause length"), subtitle: L("Used by ⌘P in the window and the menu bar menu"),
                        icon: "filled/player-pause", tint: Theme.orange) {
                    RowPicker(selection: $model.data.settings.defaultPause,
                              options: PauseDuration.allCases.map { ($0, $0.title) })
                }
            }

            FormSection(title: L("Preferences")) {
                FormRow(title: L("Language"), icon: "outline/language", tint: Theme.blue) {
                    RowPicker(selection: $model.languageChoice,
                              options: [(nil, L("Auto"))] + AppLanguage.allCases.map { ($0, $0.title) })
                }
                RowDivider(iconInset: true)
                FormRow(title: L("Theme"), icon: "filled/contrast", tint: Theme.indigo) {
                    RowPicker(selection: $model.theme, options: AppTheme.allCases.map { ($0, $0.title) })
                }
            }

            FormSection(title: L("Notifications")) {
                toggleRow(L("Connection problems"), "filled/alert-triangle", Theme.red, $model.data.settings.notifyConnectionProblems)
                RowDivider(iconInset: true)
                toggleRow(L("New VPN servers"), "filled/server", Theme.purple, $model.data.settings.notifyNewServers)
                RowDivider(iconInset: true)
                toggleRow(L("Leak Protection issues"), "filled/lock", Theme.green, $model.data.settings.notifyLeakProtection)
            }

            FormSection(title: L("Network")) {
                FormRow(title: L("Check for DNS leaks"), subtitle: L("Opens a test page in your browser"),
                        icon: "outline/world-www", tint: Theme.teal) {
                    Button(L("Run Test")) { model.runDNSLeakTest() }.capsuleButton()
                        .disabled(!model.mayUseNetwork)
                }
                RowDivider(iconInset: true)
                FormRow(title: L("Log"), subtitle: logSubtitle, icon: "filled/file-text", tint: Theme.gray) {
                    Button(L("Show…")) { showLog = true }.capsuleButton()
                }
            }

            AgentsSection()

            FormSection(title: L("Updates")) {
                FormRow(title: L("Bubble Zip \(model.appVersion)"), subtitle: updateSubtitle,
                        icon: "filled/download", tint: model.release == nil ? Theme.green : Theme.blue) {
                    if model.busy.contains("update") {
                        ProgressView().controlSize(.small)
                    } else if model.release != nil {
                        Button(L("Install…")) { model.showUpdateSheet = true }.capsuleButton(prominent: true)
                    } else {
                        Button(L("Check Now")) { Task { await model.checkForUpdates(userInitiated: true) } }.capsuleButton()
                    }
                }
                RowDivider(iconInset: true)
                FormRow(title: L("Install updates automatically"), subtitle: L("Connections, rules and settings are kept"),
                        icon: "outline/refresh-dot", tint: Theme.indigo) {
                    Toggle("", isOn: $model.data.settings.autoInstallUpdates).labelsHidden().toggleStyle(.switch)
                }
            }

            VStack(spacing: Theme.Gap.stackMd) {
                FormSection(title: L("Help")) {
                    FormRow(title: L("How to use Bubble Zip"), subtitle: L("What to press, how to get the internet back, a text for an AI"),
                            icon: "filled/help-circle", tint: Theme.blue) {
                        Button(L("Open…")) { showHelp = true }.capsuleButton()
                    }
                    RowDivider(iconInset: true)
                    FormRow(title: L("Time zone and region tips"), subtitle: L("For apps and sites that check them"),
                            icon: "filled/map-pin", tint: Theme.orange) {
                        Button(L("Learn More")) { showTips = true }.capsuleButton()
                    }
                    if !contact.isEmpty {
                        RowDivider(iconInset: true)
                        FormRow(title: L("Contact support"), subtitle: contact.hasEmail ? L("In Telegram or by email") : L("In Telegram"),
                                icon: "filled/edit", tint: Theme.green) {
                            Button(L("Write…")) { showContact = true }.capsuleButton()
                        }
                    }
                }
                // Not a text to read but a tool, so it has a card of its own.
                FormSection {
                    FormRow(title: L("Setup Assistant"), subtitle: L("Proxy, VPN and installation again"),
                            icon: "filled/wand", tint: Theme.purple) {
                        Button(L("Open…")) { model.openSetupWindow?() }.capsuleButton()
                    }
                }
            }

            FormSection(title: L("Service")) {
                FormRow(title: model.snapshot.serviceInstalled ? L("Reinstall service") : L("Install service"),
                        subtitle: L("After a macOS or sing-box update"),
                        icon: "filled/tool", tint: Theme.gray) {
                    if model.busy.contains("install") { ProgressView().controlSize(.small) }
                    else if model.snapshot.serviceInstalled { Button(L("Reinstall…")) { model.reinstall() }.capsuleButton() }
                    else { Button(L("Set Up…")) { model.openSetupWindow?() }.capsuleButton() }
                }
                RowDivider(iconInset: true)
                FormRow(title: L("Remove Bubble Zip"), subtitle: L("Takes the wall down and removes the service. The internet becomes direct"),
                        icon: "filled/trash", tint: Theme.red) {
                    if model.busy.contains("uninstall") { ProgressView().controlSize(.small) }
                    else {
                        Button(L("Remove…")) { model.uninstall() }.capsuleButton(destructive: true)
                            .disabled(!model.snapshot.serviceInstalled)
                    }
                }
            }
        }
        .sheet(isPresented: $showLog) { LogSheet() }
        .sheet(isPresented: $showTips) { TipsSheet() }
        .sheet(isPresented: $showHelp) { HelpSheet() }
        .sheet(isPresented: $showContact) { ContactSheet(contact: contact) }
        .task { logSize = await model.engine.logSize() }
        .onChange(of: showLog) { _, open in if !open { Task { logSize = await model.engine.logSize() } } }
        .onAppear {
            switch model.options.sheet {
            case "log": showLog = true
            case "tips": showTips = true
            case "help": showHelp = true
            case "contact": showContact = true
            default: break
            }
        }
    }

    @State private var logSize: Int64?
    private var contact: SupportContact { .load(sandbox: model.isSandbox) }

    private var logSubtitle: String {
        var s = L("Every connection and its route")
        if let logSize { s += " · " + TrafficSection.bytes(logSize).replacingOccurrences(of: ".0", with: "") }
        return s
    }

    private var updateSubtitle: String {
        if let r = model.release { return L("Version \(r.version) is available") }
        if !model.linksActive { return L("Update links arrive in the final build") }
        guard let d = model.data.settings.lastUpdateCheck else { return L("Not checked yet") }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let day = Calendar.current.isDateInToday(d) ? L("today") : (Calendar.current.isDateInYesterday(d) ? L("yesterday")
            : d.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Localizer.language.locale)))
        return L("Up to date · checked \(day) at \(f.string(from: d))")
    }

    private func toggleRow(_ title: String, _ icon: String, _ tint: Color, _ on: Binding<Bool>) -> some View {
        FormRow(title: title, icon: icon, tint: tint) { Toggle("", isOn: on).labelsHidden().toggleStyle(.switch) }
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
                    Text(L("A new version of Bubble Zip is available")).font(Theme.Font.title2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("Bubble Zip \(model.release?.version ?? "") — you have \(model.appVersion). Your connections, rules and settings are kept."))
                        .font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let notes = model.release?.notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Gap.stackXs) {
                    Text(L("What’s New")).font(Theme.Font.headline).padding(.bottom, 4)
                    ForEach(notes, id: \.self) { n in
                        Text("• \(n)").font(Theme.Font.callout).foregroundStyle(Theme.labelPrimary)
                    }
                }
                .padding(Theme.Pad.card)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
            }
            Toggle(L("Install updates automatically"), isOn: $model.data.settings.autoInstallUpdates)
                .toggleStyle(.checkbox)
            HStack(spacing: Theme.Gap.inlineMd) {
                Button(L("Skip")) { model.skipRelease() }
                    .buttonStyle(.plain).foregroundStyle(Theme.link).font(Theme.Font.bodyMedium)
                Spacer()
                if let p = model.updateProgress {
                    ProgressView().controlSize(.small)
                    Text(p).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                } else {
                    Button(L("Later")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
                    Button(L("Install Update")) { Task { await model.installUpdate() } }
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
                Text(L("Log")).font(Theme.Font.title2)
                Spacer()
                TextField("", text: $filter, prompt: Text(L("Filter"))).textFieldStyle(.roundedBorder).frame(width: 160)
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
            Text(L("Every connection is logged with its route. The log is readable only by administrators."))
                .font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
            HStack {
                Spacer()
                Button(L("Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(shown.joined(separator: "\n"), forType: .string)
                }.capsuleButton()
                Button(L("Refresh")) { Task { await load() } }.capsuleButton()
                Button(L("Clear Log")) { confirmClear = true }
                    .capsuleButton()
                    .disabled(clearing || loading || lines.isEmpty)
                Button(L("Done")) { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Pad.sheetX)
        .frame(width: 500)
        .task { await load() }
        .confirmationDialog(L("Clear the log?"), isPresented: $confirmClear, titleVisibility: .visible) {
            Button(L("Clear Log"), role: .destructive) { Task { await clear() } }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("All recorded connections are deleted. This cannot be undone. Protection keeps working."))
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
