import AppKit
import SwiftUI
import UniformTypeIdentifiers
import BubbleZipCore

/// Edit Rule / New Rule: what it matches (App, Website, IP, Port), where it
/// goes, and which rule set it belongs to.
struct RuleEditorSheet: View {
    @State var rule: Rule
    let setID: UUID
    let isNew: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var targetSet: UUID
    @State private var newValue = ""

    init(rule: Rule, setID: UUID, isNew: Bool) {
        _rule = State(initialValue: rule)
        self.setID = setID
        self.isNew = isNew
        _targetSet = State(initialValue: setID)
    }

    var body: some View {
        SheetScaffold(title: isNew ? "New Rule" : "Edit Rule") {
            ScrollView {
                VStack(spacing: Theme.Gap.stackMd) {
                    FormSection {
                        FormRow(title: "Name") {
                            TextField("", text: $rule.name, prompt: Text(placeholderName))
                                .textFieldStyle(.roundedBorder).frame(maxWidth: 270)
                        }
                        RowDivider()
                        FormRow(title: "Match") {
                            Picker("", selection: $rule.kind) {
                                ForEach(MatchKind.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                        }
                        ForEach(Array(rule.values.enumerated()), id: \.offset) { i, value in
                            RowDivider()
                            FormRow(title: display(value)) {
                                Button("Remove") { rule.values.remove(at: i) }
                                    .buttonStyle(.plain).foregroundStyle(Theme.link).font(Theme.Font.body)
                            }
                        }
                        RowDivider()
                        FormRow(title: "") {
                            HStack(spacing: Theme.Gap.inlineMd) {
                                TextField("", text: $newValue, prompt: Text(valuePrompt))
                                    .textFieldStyle(.roundedBorder)
                                    .font(rule.kind == .app ? Theme.Font.body : Theme.Font.mono)
                                    .onSubmit(addValue)
                                Button("Add", action: addValue).capsuleButton().disabled(!isValid(newValue))
                            }
                        }
                        if rule.kind == .app && !rule.sites.isEmpty {
                            RowDivider()
                            FormRow(title: "Only on", subtitle: rule.sites.map(display).joined(separator: ", ")) {
                                Button("Remove") { rule.sites = [] }
                                    .buttonStyle(.plain).foregroundStyle(Theme.link)
                            }
                        }
                        RowDivider()
                        FormRow(title: "Route") {
                            RowPicker(selection: $rule.route, options: RouteTarget.allCases.map { ($0, model.routeTitle($0)) })
                        }
                        RowDivider()
                        FormRow(title: "Rule set") {
                            RowPicker(selection: $targetSet, options: model.data.routing.ruleSets.filter(\.isOwn).map { ($0.id, $0.name) })
                        }
                        RowDivider()
                        FormRow(title: "On") { Toggle("", isOn: $rule.isEnabled).labelsHidden().toggleStyle(.switch) }
                    }
                    if rule.kind == .app {
                        HStack {
                            Button { chooseApp() } label: {
                                HStack(spacing: 4) { Icon("outline/plus", size: 12); Text("Add App…") }
                            }
                            .capsuleButton()
                            Spacer()
                        }
                    }
                    if let warning { Text(warning).font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .frame(maxHeight: 420)
        } footer: {
            if !isNew {
                Button("Delete") { model.deleteRule(rule.id, in: setID); dismiss() }
                    .buttonStyle(.plain).foregroundStyle(Theme.red).font(Theme.Font.bodyMedium)
            }
            Spacer()
            Button("Cancel") { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button("Save") {
                if isValid(newValue) { addValue() }
                if rule.name.trimmingCharacters(in: .whitespaces).isEmpty { rule.name = placeholderName }
                model.saveRule(rule, in: targetSet, originalSetID: setID)
                dismiss()
            }
            .capsuleButton(prominent: true)
            .keyboardShortcut(.defaultAction)
            .disabled(rule.values.isEmpty && !isValid(newValue))
        }
    }

    private var placeholderName: String {
        rule.values.first.map(display) ?? "New rule"
    }

    private var valuePrompt: String {
        switch rule.kind {
        case .app: "App name, for example Telegram"
        case .website: "example.com or geosite:openai"
        case .ip: "149.154.160.0/20 or geoip:ru"
        case .port: "22"
        }
    }

    private var warning: String? {
        switch rule.kind {
        case .app: "App rules match the process name. Apps that use Safari’s engine share Safari’s network process."
        case .website: "A domain also matches its subdomains. geosite:name uses a database from GitHub."
        case .ip: "Use a single address or a range. geoip:country uses a database from GitHub."
        case .port: "Ports match any app; combine with care."
        }
    }

    private func display(_ v: String) -> String {
        if v.hasPrefix("^") { return "Safari (system network process)" }
        if v.hasPrefix("/") { return (v as NSString).lastPathComponent }
        return v
    }

    private func isValid(_ raw: String) -> Bool {
        let v = raw.trimmingCharacters(in: .whitespaces)
        return !rule.values.contains(v) && RuleValidation.isValid(v, kind: rule.kind)
    }

    private func addValue() {
        let v = newValue.trimmingCharacters(in: .whitespaces)
        guard isValid(v) else { return }
        rule.values.append(v)
        newValue = ""
    }

    /// Picks an app and adds its process name (and its Helper, as the kit does).
    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let bundle = Bundle(url: url)
            let exe = bundle?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String ?? url.deletingPathExtension().lastPathComponent
            for name in [exe, "\(exe) Helper"] where !rule.values.contains(name) { rule.values.append(name) }
            if rule.name.isEmpty { rule.name = url.deletingPathExtension().lastPathComponent }
        }
    }
}
