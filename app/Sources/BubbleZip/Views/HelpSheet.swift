import AppKit
import BubbleZipCore
import SwiftUI

/// RU | EN at the top right of the window and on the first page of the setup.
struct LanguageSwitch: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Picker("", selection: $model.language) {
            ForEach(AppLanguage.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help(L("Language"))
        .accessibilityLabel(L("Language"))
    }
}

struct HelpButton: View {
    @State private var open = false

    var body: some View {
        Button("?") { open = true }
            .capsuleButton()
            .controlSize(.small)
            .help(L("How to use Bubble Zip"))
            .accessibilityLabel(L("How to use Bubble Zip"))
            .sheet(isPresented: $open) { HelpSheet() }
    }
}

struct HelpSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var copied = ""

    static let rescueCommand = "sudo bash \(KitPaths.rescueScript)"

    private var topics: [(String, String)] { [
        (L("Add a proxy"), L("Connections → Add Proxy… Paste the line from the seller and press Add. Then choose the Proxy mode on the Home tab.")),
        (L("Add a VPN"), L("Connections → Add Subscription… Paste the link from the VPN seller. In the Mixed mode the proxy is the main route, and the VPN is used by the apps and sites you choose on the Rules tab.")),
        (L("Send an app or a site another way"), L("Rules: add the app or site and choose Proxy, VPN or Direct. Direct shows your real IP address to that app or site.")),
        (L("There is no internet"), L("The proxy or VPN has most likely stopped, and the wall keeps everything closed so your real IP address stays hidden. The message on the Home tab says what happened and has a button to press. Choose another proxy or renew this one with the seller.")),
        (L("Turn protection off"), L("Home → choose Off in the mode switch and confirm. The wall comes down, and all apps and sites see your real IP address until you turn protection on again. A pause (in the menu bar menu) stops only what goes through the proxy.")),
        (L("Remove the app"), L("Settings → Remove Bubble Zip. The wall and the service are removed, and the internet works directly again.")),
    ] }

    private var aiText: String {
        L("Help me with Bubble Zip, a macOS app that sends the Mac’s traffic through a proxy or VPN (sing-box inside). Modes: Mixed, Proxy, VPN. A firewall wall blocks everything that tries to go around the tunnel, so when the proxy stops there is no internet, and this is intended. Tabs: Home, Connections, Rules, Settings. The log is in Settings → Help → Log. If the app does not open, the wall is removed with this command in Terminal: \(Self.rescueCommand). Explain in simple steps what to press. Do not ask me for proxy passwords, subscription links or my real IP address, and do not suggest turning protection off without a warning that my real IP address becomes visible. My problem: ")
    }

    var body: some View {
        SheetScaffold(title: L("How to use Bubble Zip"), message: nil) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
                    ForEach(topics, id: \.0) { t in
                        block(t.0, t.1)
                    }
                    block(L("The app does not open and there is no internet"),
                          L("Open Terminal, paste this command and enter the Mac’s password. It takes the wall down and stops the service. Your real IP address becomes visible."))
                    HStack(spacing: Theme.Gap.inlineMd) {
                        Text(Self.rescueCommand).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        copyButton(Self.rescueCommand)
                    }
                    block(L("Ask an AI"), L("Copy the text, paste it into any chat with an AI and add what went wrong. It has no passwords or addresses in it."))
                    copyButton(aiText, title: L("Copy the Text"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 400)
        } footer: {
            Spacer()
            Button(L("Done")) { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        }
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.Font.headline)
            Text(text).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func copyButton(_ text: String, title: String? = nil) -> some View {
        Button(copied == text ? L("Copied") : (title ?? L("Copy"))) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = text
        }
        .capsuleButton()
    }
}
