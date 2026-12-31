import AppKit
import CoreImage
import SwiftUI
import BubbleZipCore

/// One sheet for every kind of connection: paste anything, Bubble Zip
/// recognizes a SOCKS5/HTTP proxy, a VLESS link or a subscription URL.
struct AddConnectionSheet: View {
    enum Kind: String, Identifiable { case any, proxy, vpn; var id: String { rawValue } }

    let kind: Kind
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var link = ""
    @State private var scheme: ProxyScheme = .socks5
    @State private var name = ""
    @State private var nameEdited = false
    @State private var interval: UpdateInterval = .hour1
    @State private var preview: ConnectionPreview.State = .idle
    @State private var saving = false
    @State private var error: String?

    var detected: DetectedLink { LinkParser.detect(link, proxyScheme: scheme) }

    var body: some View {
        SheetScaffold(title: L("Add Connection"),
                      message: L("Paste a proxy address as your provider gave it, a VPN server link or a subscription link (a Happ link works too).")) {
            VStack(spacing: Theme.Gap.stackMd) {
                LinkField(text: $link, prompt: kind == .vpn ? "https://…, vless://…, trojan://…, hy2://…" : "user:password@host:port")
                ConnectionPreview(link: link, scheme: $scheme, name: $name, nameEdited: $nameEdited, interval: $interval, state: $preview)
                if let error {
                    Text(error).font(Theme.Font.callout).foregroundStyle(Theme.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } footer: {
            Button(L("Scan QR Code…")) { scanQR() }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.link)
                .font(Theme.Font.bodyMedium)
            Spacer()
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button {
                Task { await add() }
            } label: {
                if saving { ProgressView().controlSize(.small).frame(width: 30) } else { Text(L("Add")) }
            }
            .capsuleButton(prominent: true)
            .keyboardShortcut(.defaultAction)
            .disabled(!canAdd || saving)
        }
        .onAppear {
            if model.isSandbox, model.options.sheet == "add", link.isEmpty { link = "https://lumen.example/sub/sandbox-token" }
        }
    }

    private var canAdd: Bool {
        switch detected {
        case .proxy: true
        case .server(let s): s.outbound != nil
        case .subscription: if case .loaded(let p) = preview { !p.servers.filter(\.isSupported).isEmpty } else { false }
        case .invalid: false
        }
    }

    private func add() async {
        saving = true
        defer { saving = false }
        do {
            switch detected {
            case .proxy(let draft):
                try model.addProxy(draft, name: name)
            case .server, .subscription:
                var pre: (servers: [VPNServer], outbounds: [String: JSONValue])?
                if case .loaded(let p) = preview { pre = (p.servers, p.outbounds) }
                try await model.addSubscription(link: link.trimmingCharacters(in: .whitespacesAndNewlines),
                                                name: name, interval: interval, preloaded: pre)
            case .invalid(let why):
                error = why; return
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func scanQR() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = L("Choose a picture of the QR code")
        guard panel.runModal() == .OK, let url = panel.url, let text = QRReader.read(url) else {
            if panel.url != nil { error = L("No QR code was found in this picture.") }
            return
        }
        link = text
    }
}

/// The "Detected" box under the field, shared with Setup Assistant.
struct ConnectionPreview: View {
    struct Loaded: Equatable {
        /// The link these servers came from.
        var link: String
        var servers: [VPNServer]
        var outbounds: [String: JSONValue]
    }

    enum State: Equatable { case idle, loading, loaded(Loaded), failed(String) }

    let link: String
    @Binding var scheme: ProxyScheme
    @Binding var name: String
    @Binding var nameEdited: Bool
    @Binding var interval: UpdateInterval
    @Binding var state: State
    var showInterval = true
    @Environment(AppModel.self) private var model

    var body: some View {
        let detected = LinkParser.detect(link, proxyScheme: scheme)
        Group {
            switch detected {
            case .invalid(let why):
                if !link.isEmpty {
                    Text(why).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            default:
                FormSection {
                    if case .proxy = detected {
                        // Providers give a bare address; the user says what kind it is.
                        FormRow(title: L("Proxy type"), icon: "filled/server", tint: Theme.blue) {
                            RowPicker(selection: $scheme, options: ProxyScheme.allCases.map { ($0, $0.title) })
                        }
                    } else {
                        FormRow(title: L("Detected"), icon: isVPN(detected) ? "filled/shield-lock" : "filled/server",
                                tint: isVPN(detected) ? Theme.purple : Theme.blue) {
                            Text(detected.kindTitle).font(Theme.Font.body).foregroundStyle(Theme.labelSecondary)
                        }
                    }
                    RowDivider()
                    FormRow(title: L("Name")) {
                        TextField("", text: Binding(get: { name }, set: { name = $0; nameEdited = true }))
                            .textFieldStyle(.plain)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(Theme.labelSecondary)
                            .frame(maxWidth: 200)
                    }
                    if case .proxy(let p) = detected {
                        RowDivider()
                        FormRow(title: L("Address")) {
                            Text(verbatim: "\(ProxyConnection(name: "", host: p.host, port: p.port).maskedHost):\(p.port)")
                                .font(Theme.Font.mono).foregroundStyle(Theme.labelSecondary)
                        }
                    }
                    if isVPN(detected) {
                        RowDivider()
                        FormRow(title: L("Servers")) { serversValue }
                        if case .subscription = detected, showInterval {
                            RowDivider()
                            FormRow(title: L("Update every")) {
                                RowPicker(selection: $interval, options: UpdateInterval.allCases.map { ($0, $0.title) })
                            }
                        }
                    }
                }
            }
        }
        .task(id: link) { await load(detected) }
        .onChange(of: link, initial: true) { _, new in
            // A pasted socks5:// or http:// link sets the type; bare input keeps the picker.
            if let s = LinkParser.explicitProxyScheme(new) { scheme = s }
        }
    }

    @ViewBuilder private var serversValue: some View {
        switch state {
        case .loading: ProgressView().controlSize(.small)
        case .loaded(let l):
            let ok = l.servers.filter(\.isSupported).count
            Text(ok == l.servers.count ? L("\(ok) found") : L("\(l.servers.count) found · \(ok) supported"))
                .font(Theme.Font.body).foregroundStyle(ok == 0 ? Theme.red : Theme.labelSecondary)
        case .failed(let e): Text(e).font(Theme.Font.callout).foregroundStyle(Theme.red).lineLimit(2)
        case .idle: Text("—").foregroundStyle(Theme.labelTertiary)
        }
    }

    private func isVPN(_ d: DetectedLink) -> Bool {
        switch d { case .server, .subscription: true; default: false }
    }

    private func load(_ detected: DetectedLink) async {
        if !nameEdited { name = defaultName(detected) }
        switch detected {
        case .server, .subscription:
            let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
            // The step was opened again with Back: the servers are already here.
            if case .loaded(let l) = state, l.link == link { return }
            state = .loading
            try? await Task.sleep(for: .milliseconds(350))   // debounce typing
            guard !Task.isCancelled else { return }
            do {
                let r = try await model.loadServers(from: link)
                guard !Task.isCancelled else { return }
                state = .loaded(Loaded(link: link, servers: r.servers, outbounds: r.outbounds))
            } catch {
                guard !Task.isCancelled else { return }   // the step was left, this is not an error
                state = .failed(error.localizedDescription)
            }
        default:
            state = .idle
        }
    }

    private func defaultName(_ d: DetectedLink) -> String {
        switch d {
        case .proxy(let p):
            if let n = p.name, !n.isEmpty { return n }
            return model.data.proxies.isEmpty ? L("Main Proxy") : L("Proxy \(model.data.proxies.count + 1)")
        case .server(let s): return s.name
        case .subscription(let url):
            let host = url.host ?? "VPN"
            let label = host.split(separator: ".").first.map(String.init) ?? host
            return label.prefix(1).uppercased() + label.dropFirst() + L(" VPN")
        case .invalid: return ""
        }
    }
}

enum QRReader {
    static func read(_ url: URL) -> String? {
        guard let image = CIImage(contentsOf: url),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        else { return nil }
        return detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
    }
}

// MARK: - Edit sheets

struct EditProxySheet: View {
    @State var proxy: ProxyConnection
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var portText = ""

    var body: some View {
        SheetScaffold(title: L("Edit Proxy")) {
            FormSection {
                field(L("Name"), text: $proxy.name)
                RowDivider()
                FormRow(title: L("Type")) {
                    RowPicker(selection: $proxy.scheme, options: ProxyScheme.allCases.map { ($0, $0.title) })
                }
                RowDivider()
                FormRow(title: L("Host")) { SecretField(title: L("Host"), text: $proxy.host, prompt: LinkMask.host(proxy.host)) }
                RowDivider()
                field(L("Port"), text: $portText, mono: true)
                RowDivider()
                FormRow(title: L("User name")) {
                    SecretField(title: L("User name"), text: Binding(get: { proxy.username ?? "" }, set: { proxy.username = $0.isEmpty ? nil : $0 }),
                                prompt: proxy.username == nil ? L("None") : "")
                }
                RowDivider()
                FormRow(title: L("Password")) {
                    SecretField(title: L("Password"), text: $password, prompt: proxy.hasPassword ? L("Unchanged") : L("None"),
                                saved: proxy.hasPassword ? { (try? model.secrets.get(proxy.secretKey)) ?? nil } : nil)
                }
                RowDivider()
                field(L("Country"), text: Binding(get: { proxy.country ?? "" }, set: { proxy.country = $0.isEmpty ? nil : $0 }))
            }
            Text(L("Address, user and password are kept in the Keychain, never shown in screenshots or to AI agents.")).font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
        } footer: {
            Button(L("Delete")) { dismiss(); model.confirmDeleteProxy(proxy) }
                .buttonStyle(.plain).foregroundStyle(Theme.red).font(Theme.Font.bodyMedium)
            Spacer()
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button(L("Save")) {
                proxy.port = Int(portText) ?? proxy.port
                model.updateProxy(proxy, newPassword: password.isEmpty ? nil : password)
                dismiss()
            }
            .capsuleButton(prominent: true)
            .keyboardShortcut(.defaultAction)
            .disabled(proxy.name.isEmpty || proxy.host.isEmpty || !(1...65535).contains(Int(portText) ?? 0))
        }
        .onAppear { portText = "\(proxy.port)" }
    }

    private func field(_ title: String, text: Binding<String>, mono: Bool = false) -> some View {
        FormRow(title: title) {
            TextField("", text: text)
                .textFieldStyle(.plain)
                .font(mono ? Theme.Font.mono : Theme.Font.body)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Theme.labelSecondary)
                .frame(maxWidth: 220)
        }
    }
}

struct EditSubscriptionSheet: View {
    @State var subscription: VPNSubscription
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var original = ""

    var body: some View {
        SheetScaffold(title: subscription.kind == .single ? L("Edit VPN Server") : L("Edit Subscription")) {
            LinkField(text: $link, prompt: "https://…, vless://…, trojan://…, hy2://…")
            FormSection {
                FormRow(title: L("Name")) {
                    TextField("", text: $subscription.name).textFieldStyle(.plain).multilineTextAlignment(.trailing)
                        .foregroundStyle(Theme.labelSecondary).frame(maxWidth: 220)
                }
                if subscription.kind == .subscription {
                    RowDivider()
                    FormRow(title: L("Update every")) {
                        RowPicker(selection: $subscription.updateInterval, options: UpdateInterval.allCases.map { ($0, $0.title) })
                    }
                }
            }
            Text(L("The link is kept in the Keychain. New servers are announced, never applied silently."))
                .font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
        } footer: {
            Button(L("Delete")) { dismiss(); model.confirmDeleteSubscription(subscription) }
                .buttonStyle(.plain).foregroundStyle(Theme.red).font(Theme.Font.bodyMedium)
            Spacer()
            Button(L("Cancel")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button(L("Save")) {
                if let i = model.data.subscriptions.firstIndex(where: { $0.id == subscription.id }) {
                    model.data.subscriptions[i].name = subscription.name
                    model.data.subscriptions[i].updateInterval = subscription.updateInterval
                }
                let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != original, !trimmed.isEmpty {
                    try? model.secrets.set(subscription.urlSecretKey, trimmed)
                    Task { await model.refreshSubscription(subscription.id) }
                }
                dismiss()
            }
            .capsuleButton(prominent: true)
            .keyboardShortcut(.defaultAction)
            .disabled(subscription.name.isEmpty)
        }
        .onAppear {
            original = ((try? model.secrets.get(subscription.urlSecretKey)) ?? nil) ?? ""
            link = original
        }
    }
}
