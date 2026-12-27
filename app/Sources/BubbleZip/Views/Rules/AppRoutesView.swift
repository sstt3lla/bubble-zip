import SwiftUI
import BubbleZipCore

extension AppModel {
    var appRoutes: [(RouteTarget, String)] { [(.proxy, L("Proxy")), (.vpn, "VPN"), (.direct, L("Direct"))] }

    func routeNote(_ route: RouteTarget, saved: Bool = false) -> String? {
        switch route {
        case .vpn where data.activeVPN?.supportedServers.isEmpty != false:
            saved ? L("This rule blocks traffic until a VPN is selected.") : L("Select a VPN subscription in Connections first.")
        case .proxy where data.activeProxy == nil:
            saved ? L("This rule blocks traffic until a proxy is selected.") : L("Select a proxy in Connections first.")
        case .direct: L("Direct shows your real IP address")
        default: nil
        }
    }
}

/// Shortcuts into the regular editable preset. Its priority and enabled state still apply.
struct AppRoutesView: View {
    @Environment(AppModel.self) private var model
    @State private var picking = false

    var body: some View {
        if model.data.pause != nil {
            Text(L("Paused. Proxy traffic is blocked until you resume.")).font(Theme.Font.subheadline)
        } else if model.data.mode == .off {
            Text(L("Protection is off. App rules work in Split mode.")).font(Theme.Font.subheadline)
        } else if model.data.mode != .split {
            Button(L("Switch to Split")) { model.requestMode(.split) }.capsuleButton()
        }
        FormSection(title: L("App routes"), footer: L("Other traffic follows the remaining rules and the default route.")) {
            if let set = model.data.routing.appRouteSet, !set.isEnabled {
                FormRow(title: set.name, subtitle: L("Off")) {
                    Button(L("Turn On")) {
                        var enabled = set
                        enabled.isEnabled = true
                        model.updateRuleSet(enabled)
                    }.capsuleButton()
                }
            } else {
                if let set = model.data.routing.appRouteSet {
                    if model.data.routing.ruleSets.first?.id != set.id {
                        FormRow(title: L("Earlier presets may override these routes.")) {
                            Button(L("Move to top")) { model.setPriority(set.id, index: 0) }.capsuleButton()
                        }
                        RowDivider()
                    }
                    ForEach(set.rules.filter(\.isSingleAppRoute)) { rule in
                        FormRow(title: rule.name, subtitle: model.routeNote(rule.route, saved: true)) {
                            HStack(spacing: Theme.Gap.inlineLg) {
                                RowPicker(selection: Binding(get: { rule.route }, set: { update(rule, in: set.id, to: $0) }),
                                          options: model.appRoutes)
                                Button(L("Remove rule")) { model.deleteRule(rule.id, in: set.id) }
                                    .buttonStyle(.plain).foregroundStyle(Theme.link)
                            }
                        }
                        .help(rule.values.map { AppTarget.displayName(ofValue: $0) }.joined(separator: ", "))
                        RowDivider()
                    }
                }
                Button { picking = true } label: {
                    FormRow(title: L("Add App…"), subtitle: L("Choose a running or installed app"), icon: "filled/apps") { Chevron() }
                }.buttonStyle(.plain)
            }
        }
        .sheet(isPresented: $picking) {
            AppPickerSheet(existing: [], onRoute: { apps, route in
                model.data.routing.routeApps(apps, via: route, presetName: L("App routes"))
            })
        }
    }

    private func update(_ rule: Rule, in id: UUID, to route: RouteTarget) {
        guard route != rule.route else { return }
        func apply() {
            guard var current = model.ruleSet(id)?.rules.first(where: { $0.id == rule.id }) else { return }
            current.route = route
            model.saveRule(current, in: id, originalSetID: id)
        }
        if let message = model.routeNote(route) {
            if route == .direct {
                model.alert = AppAlert(title: rule.name, message: message, confirmTitle: L("Direct"), destructive: false) { apply() }
            } else {
                model.alert = AppAlert(title: rule.name, message: message)
            }
        } else { apply() }
    }
}
