import SwiftUI
import UniformTypeIdentifiers
import BubbleZipCore

/// Tab 3: the rule-set list, or one opened rule set (drill-in, no expanding).
struct RulesTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Same rule as tabs: the old screen leaves at once, the new one slides
        // in 12 pt from the side it comes from and fades in. No overlap.
        Group {
            if let id = model.openRuleSetID, model.ruleSet(id) != nil {
                RuleSetView(setID: id)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: 12)).animation(.smooth(duration: 0.24)),
                        removal: .identity))
            } else {
                RulesView()
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: -12)).animation(.smooth(duration: 0.24)),
                        removal: .identity))
            }
        }
    }
}

struct RulesView: View {
    @Environment(AppModel.self) private var model
    @State private var newPreset = false
    @State private var githubPreset = false
    @State private var renaming: RuleSet?
    @State private var dragging: UUID?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: Theme.Gap.section) {
            if model.data.mode == .proxy || model.data.mode == .vpn {
                Text(model.data.mode == .proxy
                     ? L("Proxy mode is on: everything goes through the proxy. The choices below work in Mixed mode.")
                     : L("VPN mode is on: everything goes through the VPN. The choices below work in Mixed mode."))
                    .font(Theme.Font.subheadline).foregroundStyle(Theme.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Pad.sectionHeaderX)
            }

            FormSection(title: L("Default Route")) {
                FormRow(title: L("Everything else goes through")) {
                    RowPicker(selection: $model.data.routing.defaultRoute, options: [
                        (.proxy, model.routeTitle(.proxy)), (.vpn, model.routeTitle(.vpn)), (.direct, L("Direct")),
                    ])
                }
                RowDivider()
                FormRow(title: L("Local network goes direct")) {
                    Toggle("", isOn: $model.data.routing.localNetworkDirect).labelsHidden().toggleStyle(.switch)
                }
                RowDivider()
                FormRow(title: L("Apple services go direct"),
                        subtitle: L("macOS updates, iCloud and the App Store. Apple sees your real address, other apps stay behind the proxy")) {
                    Toggle("", isOn: $model.data.routing.appleDirect).labelsHidden().toggleStyle(.switch)
                }
                RowDivider()
                FormRow(title: L("Block QUIC"), subtitle: L("Recommended: browsers fall back to HTTPS through the proxy")) {
                    Toggle("", isOn: $model.data.routing.blockQUIC).labelsHidden().toggleStyle(.switch)
                }
            }

            FormSection(title: L("Rule Sets"), footer: L("Checked from top to bottom, after the apps and websites below: the first match wins. Drag to reorder.")) {
                ForEach(Array(model.data.routing.visibleRuleSets.enumerated()), id: \.element.id) { i, set in
                    if i > 0 { RowDivider() }
                    row(set)
                }
                if !model.data.routing.visibleRuleSets.isEmpty { RowDivider() }
                FormRow(title: L("Update presets"), subtitle: L("Daily from GitHub")) {
                    if model.busy.contains("presets") {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(L("Update Now")) { Task { await model.updatePresets() } }.capsuleButton()
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                Menu(L("Add…")) {
                    Button(L("New Preset…")) { newPreset = true }
                    Button(L("Preset from GitHub…")) {
                        if model.linksActive { githubPreset = true } else { model.showLinksPlaceholder(L("Adding presets from GitHub")) }
                    }
                    Divider()
                    Button(L("Import from File…")) { model.importRuleSet() }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .font(Theme.Font.bodyMedium)
                .foregroundStyle(Theme.link)
                .tint(Theme.link)
                .padding(.trailing, Theme.Pad.sectionHeaderX)
                .frame(height: 28)
            }

            AppRoutesView()
        }
        .sheet(isPresented: $newPreset) {
            NameSheet(title: L("New Preset"), placeholder: L("Work, Messengers…"), confirm: L("Create")) { name in
                let set = model.addRuleSet(name: name)
                model.openRuleSetID = set.id
            }
        }
        .sheet(isPresented: $githubPreset) { GitHubPresetSheet() }
        .sheet(item: $renaming) { set in
            NameSheet(title: L("Rename Preset"), placeholder: set.name, confirm: L("Rename"), initial: set.name) { name in
                var s = set; s.name = name; model.updateRuleSet(s)
            }
        }
    }

    private func subtitle(_ set: RuleSet) -> String {
        var parts: [String] = []
        if let r = set.remote {
            parts.append(r.sourceName)
            if let d = set.lastUpdated { parts.append(L("updated \(ConnectionsView.relative(d))")) }
        } else {
            parts.append(L("Your preset"))
            parts.append(L("Rules: \(set.rules.count)"))
        }
        if !set.isEnabled { parts.append(L("turned off")) }
        return parts.joined(separator: " · ")
    }

    private func row(_ set: RuleSet) -> some View {
        Button { model.openRuleSetID = set.id } label: {
            FormRow(title: set.name, subtitle: subtitle(set), dimmed: !set.isEnabled) {
                HStack(spacing: Theme.Gap.inlineMd) {
                    if !set.isEnabled {
                        RouteTag(title: L("Off"), color: Theme.labelTertiary)
                    } else if let r = set.remote {
                        RouteTag(title: model.routeTitle(r.route), color: Theme.routeColor(r.route))
                    }
                    Chevron()
                }
            }
        }
        .buttonStyle(.plain)
        .opacity(dragging == set.id ? 0.4 : 1)
        .draggable(set.id.uuidString) {
            Text(set.name).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        }
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let id = UUID(uuidString: raw), id != set.id else { return false }
            withAnimation(.snappy) { model.moveRuleSet(id, before: set.id) }
            return true
        } isTargeted: { _ in }
        .contextMenu {
            Button(L("Open \(set.name)")) { model.openRuleSetID = set.id }
            Button(set.isEnabled ? L("Turn Off") : L("Turn On")) {
                var s = set; s.isEnabled.toggle(); model.updateRuleSet(s)
            }
            if set.isOwn { Button(L("Rename…")) { renaming = set } }
            Button(L("Duplicate")) { model.duplicateRuleSet(set.id) }
            Divider()
            Button(L("Delete…"), role: .destructive) { model.confirmDeleteRuleSet(set) }
        }
        .accessibilityHint(L("Opens the rule set"))
    }
}

// MARK: - One rule set

struct RuleSetView: View {
    let setID: UUID
    @Environment(AppModel.self) private var model
    @State private var editing: EditingRule?

    struct EditingRule: Identifiable {
        var rule: Rule
        var isNew: Bool
        var id: UUID { rule.id }
    }

    var body: some View {
        if let set = model.ruleSet(setID) {
            content(set)
                .sheet(item: $editing) { e in RuleEditorSheet(rule: e.rule, setID: setID, isNew: e.isNew) }
                .onAppear {
                    if model.options.sheet == "rule", let r = set.rules.first { editing = EditingRule(rule: r, isNew: false) }
                }
        }
    }

    private var sets: [RuleSet] { model.data.routing.visibleRuleSets }

    private func position(_ set: RuleSet) -> String {
        guard let i = sets.firstIndex(where: { $0.id == set.id }) else { return "" }
        let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
        return i < ordinals.count ? L("checked \(ordinals[i])") : L("checked #\(i + 1)")
    }

    @ViewBuilder
    private func content(_ set: RuleSet) -> some View {
        let binding = Binding<RuleSet>(get: { model.ruleSet(setID) ?? set }, set: { model.updateRuleSet($0) })
        VStack(alignment: .leading, spacing: Theme.Gap.section) {
            VStack(alignment: .leading, spacing: Theme.Gap.stackXs) {
                // Room for "‹ Rules": the link itself is pinned in the window
                // (`RulesBackLink` in RootView), because a link that scrolls into
                // the title-bar zone stays visible but stops taking clicks.
                Color.clear.frame(height: 18).padding(.bottom, 6)
                Text(set.name).font(Theme.Font.title).foregroundStyle(Theme.labelPrimary)
                Text(set.isOwn ? L("Your preset · \(set.rules.count) rules · \(position(set))")
                               : L("\(set.remote?.sourceName ?? "GitHub") preset · \(position(set))"))
                    .font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
            }
            .padding(.horizontal, Theme.Pad.sectionHeaderX)

            FormSection(title: L("Preset")) {
                FormRow(title: L("On"), subtitle: L("Turns all rules of this preset on or off")) {
                    Toggle("", isOn: binding.isEnabled).labelsHidden().toggleStyle(.switch)
                }
                RowDivider()
                FormRow(title: L("Name")) {
                    TextField("", text: binding.name).textFieldStyle(.plain).multilineTextAlignment(.trailing)
                        .foregroundStyle(Theme.labelSecondary).frame(maxWidth: 220)
                }
                RowDivider()
                FormRow(title: L("Priority"), subtitle: L("Rule sets are checked from top to bottom")) {
                    RowPicker(selection: Binding(get: { sets.firstIndex { $0.id == setID } ?? 0 },
                                                 set: { model.setPriority(setID, index: $0) }),
                              options: sets.indices.map { i in
                                  let after = i == 0 ? L("first") : L("after \(sets.filter { $0.id != setID }[safe: i - 1]?.name ?? "")")
                                  return (i, L("\(i + 1) of \(sets.count) · \(after)"))
                              })
                }
                if let remote = set.remote {
                    RowDivider()
                    FormRow(title: L("Route")) {
                        RowPicker(selection: Binding(get: { remote.route }, set: { r in
                            var s = model.ruleSet(setID) ?? set; s.remote?.route = r; model.updateRuleSet(s)
                        }), options: RouteTarget.allCases.map { ($0, model.routeTitle($0)) })
                    }
                    RowDivider()
                    FormRow(title: L("Rule databases"), subtitle: remote.tags.joined(separator: ", "))
                    RowDivider()
                    FormRow(title: L("Updated"), subtitle: set.lastUpdated.map { ConnectionsView.relative($0) } ?? L("Never")) {
                        if model.busy.contains("presets") { ProgressView().controlSize(.small) }
                        else { Button(L("Update Now")) { Task { await model.updatePresets() } }.capsuleButton() }
                    }
                }
            }

            if set.isOwn {
                FormSection(title: L("Rules"), actionTitle: L("Add Rule…"),
                            action: { editing = EditingRule(rule: Rule(name: "", kind: .app, values: [], route: .vpn), isNew: true) },
                            footer: L("Click a rule to see what it matches and edit it. Drag to change the order inside the preset.")) {
                    if set.rules.isEmpty { FormRow(title: L("No rules yet"), subtitle: L("Add an app, a website or an address")) }
                    ForEach(Array(set.rules.enumerated()), id: \.element.id) { i, rule in
                        if i > 0 { RowDivider() }
                        ruleRow(rule)
                    }
                }
            }

            FormSection(title: L("Share")) {
                FormRow(title: L("Duplicate preset")) {
                    Button(L("Duplicate")) { model.duplicateRuleSet(setID) }.capsuleButton()
                }
                RowDivider()
                FormRow(title: L("Export as a file"), subtitle: L("Share the preset or keep a backup")) {
                    Button(L("Export…")) { model.exportRuleSet(set) }.capsuleButton()
                }
                RowDivider()
                FormRow(title: L("Delete preset"), subtitle: set.isOwn ? L("Its rules are removed too") : L("Only this preset is removed")) {
                    Button(L("Delete…")) { model.confirmDeleteRuleSet(set) }.capsuleButton(destructive: true)
                }
            }
        }
    }

    private func ruleRow(_ rule: Rule) -> some View {
        Button { editing = EditingRule(rule: rule, isNew: false) } label: {
            FormRow(title: rule.name.isEmpty ? rule.values.joined(separator: ", ") : rule.name, dimmed: !rule.isEnabled) {
                if rule.isEnabled {
                    RouteTag(title: model.routeTitle(rule.route), color: Theme.routeColor(rule.route))
                } else {
                    RouteTag(title: L("Off"), color: Theme.labelTertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .draggable(rule.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let id = UUID(uuidString: raw), id != rule.id else { return false }
            withAnimation(.snappy) { model.moveRule(id, before: rule.id, in: setID) }
            return true
        }
        .contextMenu {
            Button(L("Edit…")) { editing = EditingRule(rule: rule, isNew: false) }
            Button(rule.isEnabled ? L("Turn Off") : L("Turn On")) {
                var r = rule; r.isEnabled.toggle(); model.saveRule(r, in: setID, originalSetID: setID)
            }
            Divider()
            Button(L("Delete"), role: .destructive) { model.deleteRule(rule.id, in: setID) }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Small sheets

struct NameSheet: View {
    let title: String
    let placeholder: String
    let confirm: String
    var initial = ""
    let onConfirm: (String) -> Void
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: title) {
            TextField("", text: $name, prompt: Text(placeholder))
                .textFieldStyle(.roundedBorder)
                .onSubmit(done)
        } footer: {
            Spacer()
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button(confirm, action: done).capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { name = initial }
    }

    private func done() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        onConfirm(n)
        dismiss()
    }
}

struct GitHubPresetSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var tags = ""
    @State private var route: RouteTarget = .direct

    var parsedTags: [String] {
        tags.split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map { $0.lowercased().replacingOccurrences(of: ":", with: "-") }
            .filter { $0.hasPrefix("geosite-") || $0.hasPrefix("geoip-") }
    }

    var body: some View {
        SheetScaffold(title: L("Preset from GitHub"),
                      message: L("Rule databases from SagerNet/sing-geosite and sing-geoip, for example geosite-netflix or geoip-ru. They update daily.")) {
            FormSection {
                FormRow(title: L("Name")) {
                    TextField("", text: $name, prompt: Text(L("Streaming"))).textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing).frame(maxWidth: 220)
                }
                RowDivider()
                FormRow(title: L("Databases")) {
                    TextField("", text: $tags, prompt: Text(L("geosite-netflix, geoip-ru"))).textFieldStyle(.plain)
                        .font(Theme.Font.mono).multilineTextAlignment(.trailing).frame(maxWidth: 240)
                }
                RowDivider()
                FormRow(title: L("Route")) {
                    RowPicker(selection: $route, options: RouteTarget.allCases.map { ($0, model.routeTitle($0)) })
                }
            }
        } footer: {
            Spacer()
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button(L("Add")) {
                let n = name.isEmpty ? (parsedTags.first ?? L("Preset")) : name
                let t = parsedTags
                dismiss()
                Task { await model.addRemotePreset(name: n, tags: t, route: route) }
            }
            .capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
            .disabled(parsedTags.isEmpty)
        }
    }
}
