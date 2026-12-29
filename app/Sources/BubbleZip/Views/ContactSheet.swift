import AppKit
import BubbleZipCore
import SwiftUI

extension SupportContact {
    static func load(sandbox: Bool) -> SupportContact {
        let file = IconCache.bundle.url(forResource: "contact", withExtension: "json", subdirectory: "Support")
            .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(SupportContact.self, from: $0) }
        let contact = file ?? SupportContact(telegramBot: "", email: "")
        // The screenshots show the window before the real names are known.
        return contact.isEmpty && sandbox ? SupportContact(telegramBot: "example_bot", email: "support@example.com") : contact
    }
}

/// Help → Contact support. The code opens the same chat on a phone: when the
/// protection cut this Mac off, the link here would not open.
struct ContactSheet: View {
    let contact: SupportContact
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var copied = false

    private static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return [v.majorVersion, v.minorVersion, v.patchVersion].map(String.init).joined(separator: ".")
    }

    private var telegram: URL? { contact.telegramURL(app: AppInfo.version, system: Self.system) }

    private var letter: URL? {
        contact.mailURL(subject: L("Bubble Zip: my question"),
                        body: L("What happened, or what is missing:") + "\n\n\n" + L("What I did before that:") + "\n\n\n"
                            + L("Please do not write passwords, subscription links or proxy addresses here.") + "\n"
                            + "Bubble Zip \(AppInfo.version), macOS \(Self.system)")
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: Theme.Gap.stackXs) {
                Text(L("Contact support")).font(Theme.Font.title2).foregroundStyle(Theme.labelPrimary)
                Text(L("Tell us what is broken, share an idea or your impression.")).font(Theme.Font.callout)
                    .foregroundStyle(Theme.labelSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)

            if let telegram { chat(telegram) }
            if let letter { mail(letter) }
        }
        .padding(.horizontal, Theme.Pad.sheetX)
        .padding(.top, 32)
        .padding(.bottom, 24)
        .frame(width: 380)
        .cornerClose { dismiss() }
    }

    /// The card stays light in dark mode too: the code is drawn straight on it and has to scan.
    private func chat(_ url: URL) -> some View {
        VStack(spacing: 16) {
            if let grid = SupportQR.grid(url.absoluteString) {
                SupportQRView(grid: grid, label: L("QR code of the support chat"))
                    .overlay { Icon("filled/help-circle", size: 168 * SupportQR.logoShare).foregroundStyle(Theme.accent) }
                    .frame(width: 168, height: 168)
            }
            Text(L("No internet on this Mac? Scan the code with your phone.")).font(Theme.Font.callout)
                .foregroundStyle(Theme.labelSecondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button(L("Open Telegram")) { model.open(url) }.capsuleButton(prominent: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color(white: 0.955), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .environment(\.colorScheme, .light)
    }

    private func mail(_ url: URL) -> some View {
        VStack(spacing: Theme.Gap.stackSm) {
            HStack(spacing: Theme.Gap.inlineMd) {
                Button(L("Write an Email")) { model.open(url) }.capsuleButton()
                Button(copied ? L("Copied") : L("Copy Address")) { copy() }.capsuleButton()
            }
            Text(verbatim: contact.email).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary).textSelection(.enabled)
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(contact.email, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
