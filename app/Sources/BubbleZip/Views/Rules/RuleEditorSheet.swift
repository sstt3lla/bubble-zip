import SwiftUI
import BubbleZipCore

/// Edit Rule / New Rule: what it matches (App, Website, IP, Port), where it
/// goes. A new rule joins the rule set it was added from.
struct RuleEditorSheet: View {
    @State var rule: Rule
    let setID: UUID
    let isNew: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var newValue = ""
    @State private var pickingApps = false

    init(rule: Rule, setID: UUID, isNew: Bool) {
        _rule = State(initialValue: rule)
        self.setID = setID
        self.isNew = isNew
    }

    var body: some View {
        SheetScaffold(title: isNew ? L("New Rule") : L("Edit Rule")) {
            ScrollView {
                VStack(spacing: Theme.Gap.stackMd) {
                    FormSection {
                        FormRow(title: L("Name")) {
                            TextField("", text: $rule.name, prompt: Text(placeholderName))
                                .textFieldStyle(.roundedBorder).frame(maxWidth: 270)
                        }
                        RowDivider()
                        FormRow(title: L("Match")) {
                            // A menu: four equal segments do not fit the sheet in Russian.
                            RowPicker(selection: $rule.kind, options: MatchKind.allCases.map { ($0, $0.title) })
                        }
                        ForEach(Array(rule.values.enumerated()), id: \.offset) { i, value in
                            RowDivider()
                            FormRow(title: display(value)) {
                                Button(L("Remove")) { rule.values.remove(at: i) }
                                    .buttonStyle(.plain).foregroundStyle(Theme.link).font(Theme.Font.body)
                            }
                        }
                        RowDivider()
                        FormRow(title: "") {
                            if rule.kind == .app {
                                Button { pickingApps = true } label: {
                                    HStack(spacing: 4) { Icon("outline/plus", size: 12); Text(L("Add App…")) }
                                }
                                .capsuleButton()
                            } else {
                                HStack(spacing: Theme.Gap.inlineMd) {
                                    TextField("", text: $newValue, prompt: Text(valuePrompt))
                                        .textFieldStyle(.roundedBorder)
                                        .font(Theme.Font.mono)
                                        .onSubmit(addValue)
                                    Button(L("Add"), action: addValue).capsuleButton().disabled(!isValid(newValue))
                                }
                            }
                        }
                        if rule.kind == .app && !rule.sites.isEmpty {
                            RowDivider()
                            FormRow(title: L("Only on"), subtitle: rule.sites.map(display).joined(separator: ", ")) {
                                Button(L("Remove")) { rule.sites = [] }
                                    .buttonStyle(.plain).foregroundStyle(Theme.link)
                            }
                        }
                        RowDivider()
                        FormRow(title: L("Route")) {
                            RowPicker(selection: $rule.route, options: RouteTarget.allCases.map { ($0, model.routeTitle($0)) })
                        }
                        RowDivider()
                        FormRow(title: L("On")) { Toggle("", isOn: $rule.isEnabled).labelsHidden().toggleStyle(.switch) }
                    }
                    if rule.route == .direct {
                        Text(L("Direct shows your real IP address")).font(Theme.Font.subheadline).foregroundStyle(Theme.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let warning { Text(warning).font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .frame(maxHeight: 420)
            // Text typed for one kind of match must not be saved as another.
            .onChange(of: rule.kind) { newValue = "" }
            .sheet(isPresented: $pickingApps) { AppPickerSheet(existing: rule.values, onAdd: add) }
            .onAppear { if model.options.sheet == "rule-apps" { pickingApps = true } }
        } footer: {
            if !isNew {
                Button(L("Delete")) { model.deleteRule(rule.id, in: setID); dismiss() }
                    .buttonStyle(.plain).foregroundStyle(Theme.red).font(Theme.Font.bodyMedium)
            }
            Spacer()
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button(L("Save")) {
                if isValid(newValue) { addValue() }
                if rule.name.trimmingCharacters(in: .whitespaces).isEmpty { rule.name = placeholderName }
                model.saveRule(rule, in: setID, originalSetID: setID)
                dismiss()
            }
            .capsuleButton(prominent: true)
            .keyboardShortcut(.defaultAction)
            .disabled(rule.values.isEmpty && !isValid(newValue))
        }
    }

    private var placeholderName: String {
        rule.values.first.map(display) ?? L("New rule")
    }

    private var valuePrompt: String {
        switch rule.kind {
        case .app: ""
        case .website: L("example.com or geosite:openai")
        case .ip: L("149.154.160.0/20 or geoip:ru")
        case .port: "22"
        }
    }

    private var warning: String? {
        switch rule.kind {
        case .app: L("A rule covers every program inside the app. A rule for Safari also covers web pages shown inside other apps, because macOS loads them with the same system process.")
        case .website: L("A domain also matches its subdomains. geosite:name uses a database from GitHub.")
        case .ip: L("Use a single address or a range. geoip:country uses a database from GitHub.")
        case .port: L("Ports match any app; combine with care.")
        }
    }

    private func display(_ v: String) -> String {
        rule.kind == .app ? AppTarget.displayName(ofValue: v) : v
    }

    /// A pasted link becomes the name of its site.
    private func normalized(_ raw: String) -> String {
        let v = raw.trimmingCharacters(in: .whitespaces)
        return rule.kind == .website ? RuleValidation.siteName(v) ?? v : v
    }

    private func isValid(_ raw: String) -> Bool {
        let v = normalized(raw)
        return !rule.values.contains(v) && RuleValidation.isValid(v, kind: rule.kind)
    }

    private func addValue() {
        let v = normalized(newValue)
        guard isValid(v) else { return }
        rule.values.append(v)
        newValue = ""
    }

    private func add(_ apps: [AppTarget]) {
        for value in apps.flatMap(\.ruleValues) where !rule.values.contains(value) { rule.values.append(value) }
        if rule.name.isEmpty, let first = apps.first { rule.name = first.name }
    }
}
