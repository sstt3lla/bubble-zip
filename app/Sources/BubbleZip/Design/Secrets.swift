import AppKit
import SwiftUI
import BubbleZipCore

// Secrets (passwords, user names, proxy addresses, subscription links) are
// never drawn in clear in the regular window: inputs are secure fields and
// read-outs are masked. The user can reveal a value in a small panel that is
// excluded from screenshots and screen sharing (`sharingType = .none`) and
// closes by itself.

/// A floating panel that shows one secret value, hidden from screen capture.
@MainActor
final class SecretRevealPanel {
    static let shared = SecretRevealPanel()
    private var panel: NSPanel?
    private var closeTask: Task<Void, Never>?

    func show(title: String, value: String, near anchor: NSPoint? = nil) {
        close()
        let view = SecretRevealView(title: title, value: value) { [weak self] in self?.close() }
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                        styleMask: [.titled, .closable, .utilityWindow, .hudWindow, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.title = title
        p.contentView = host
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.hidesOnDeactivate = true
        // The point of the panel: screenshots, recordings and screen sharing leave it out.
        p.sharingType = .none
        let mouse = anchor ?? NSEvent.mouseLocation
        p.setFrameTopLeftPoint(NSPoint(x: mouse.x - 40, y: mouse.y - 12))
        p.orderFrontRegardless()
        panel = p
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            self?.close()
        }
    }

    func close() {
        closeTask?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct SecretRevealView: View {
    let title: String
    let value: String
    let onClose: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(4)
                .frame(minWidth: 260, maxWidth: 420, alignment: .leading)
            HStack(spacing: 8) {
                Icon("outline/eye-off", size: 12)
                Text(L("Hidden from screenshots · closes in 15 s")).font(.system(size: 10))
                Spacer()
                Button(copied ? L("Copied") : L("Copy")) {
                    SecretClipboard.copy(value)
                    copied = true
                }
                .controlSize(.small)
                Button(L("Hide"), action: onClose).controlSize(.small)
            }
            .foregroundStyle(.secondary)
        }
        .padding(12)
    }
}

/// Copies a secret so clipboard managers skip it, and clears it after 30 s.
enum SecretClipboard {
    static func copy(_ value: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        // nspasteboard.org convention: clipboard managers do not store concealed items.
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let count = pb.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            if pb.changeCount == count { pb.clearContents() }
        }
    }
}

/// The eye button that reveals a secret in the capture-proof panel.
struct RevealButton: View {
    let title: String
    let value: () -> String?

    var body: some View {
        Button {
            if let v = value(), !v.isEmpty { SecretRevealPanel.shared.show(title: title, value: v) }
        } label: {
            Icon("outline/eye-off", size: 14).foregroundStyle(Theme.labelSecondary)
        }
        .buttonStyle(.plain)
        .help(L("Show — in a panel hidden from screenshots"))
        .accessibilityLabel(L("Show \(title)"))
    }
}

/// A secret text input: typed as dots, masked when shown, revealed only in the panel.
struct SecretField: View {
    let title: String
    @Binding var text: String
    var prompt: String = ""
    var mask: (String) -> String = { _ in "••••••" }

    var body: some View {
        HStack(spacing: Theme.Gap.inlineSm) {
            SecureField("", text: $text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 200)
            RevealButton(title: title) { text }
                .opacity(text.isEmpty ? 0.3 : 1)
                .disabled(text.isEmpty)
        }
    }
}
