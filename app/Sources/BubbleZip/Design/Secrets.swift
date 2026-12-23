import AppKit
import SwiftUI
import BubbleZipCore

// Secrets (passwords, user names, proxy addresses, subscription links) are
// never drawn in clear in the regular window: inputs are secure fields and
// read-outs are masked. The eye shows the value right in the field. The letters
// themselves are drawn by a transparent window that lies exactly over the field
// and is excluded from screenshots and screen sharing (`sharingType = .none`).
// The caret, the selection, clicks and typing stay with the secure field below.

/// A secure input whose text can be shown in place.
struct SecretInput: View {
    @Binding var text: String
    var prompt = ""
    var trailing = false
    @Binding var revealed: Bool
    var focused: FocusState<Bool>.Binding

    var body: some View {
        // One font for the field, empty or not; only the prompt has its own. A font that
        // changes with the first letter does not reach the open editor: the dots stayed
        // wider than the letters above them, and the caret ran away to the right.
        SecureField("", text: $text, prompt: Text(prompt).font(trailing ? Theme.Font.body : Theme.Font.mono))
            .textFieldStyle(.plain)
            .font(Theme.Font.mono)
            .multilineTextAlignment(trailing ? .trailing : .leading)
            // The dots give way to the letters drawn above them.
            .foregroundStyle(revealed && !text.isEmpty ? Color.clear : Theme.labelPrimary)
            .focused(focused)
            .overlay {
                if revealed { SecretText(text: text, trailing: trailing).allowsHitTesting(false) }
            }
            // Hidden again by itself: 15 s without typing, or on leaving the app.
            .task(id: [revealed ? 1 : 0, text.hashValue]) {
                guard revealed else { return }
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled { revealed = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in revealed = false }
    }
}

/// The eye that shows and hides a secret in its field; next to it, while the
/// value is shown, a copy button (a secure field does not copy).
struct RevealButton: View {
    let title: String
    @Binding var revealed: Bool
    let value: () -> String

    var body: some View {
        HStack(spacing: Theme.Gap.inlineSm) {
            if revealed { CopySecretButton(title: title, value: value) }
            Button { revealed.toggle() } label: {
                Icon(revealed ? "filled/eye" : "outline/eye-off", size: 14).foregroundStyle(Theme.labelSecondary)
            }
            .help(revealed ? L("Hide") : L("Show. Screenshots and screen sharing do not see it"))
            .accessibilityLabel(revealed ? L("Hide \(title)") : L("Show \(title)"))
        }
        .buttonStyle(.plain)
    }
}

/// Copies a secret; for 2 s the icon says that it is done (as in Support).
struct CopySecretButton: View {
    let title: String
    let value: () -> String
    @State private var copied: Bool
    @State private var reset: Task<Void, Never>?

    init(title: String, value: @escaping () -> String, copied: Bool = false) {
        self.title = title
        self.value = value
        _copied = State(initialValue: copied)
    }

    var body: some View {
        Button {
            SecretClipboard.copy(value())
            copied = true
            reset?.cancel()
            reset = Task {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { copied = false }
            }
        } label: {
            Icon(copied ? "filled/circle-check" : "filled/copy", size: 14)
                .foregroundStyle(copied ? Theme.labelPrimary : Theme.labelSecondary)
        }
        .help(copied ? L("Copied") : L("Copy. The clipboard is cleared after 30 seconds"))
        .accessibilityLabel(copied ? L("Copied") : L("Copy \(title)"))
    }
}

/// A secret row value: dots, shown in place by the eye.
struct SecretField: View {
    let title: String
    @Binding var text: String
    var prompt: String = ""
    /// The saved value when the field starts empty (“Unchanged”); it is put into the field to be shown.
    var saved: (() -> String?)?
    @State private var revealed = LaunchOptions.current.sandbox && LaunchOptions.current.reveal
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.Gap.inlineMd) {
            SecretInput(text: $text, prompt: prompt, trailing: true, revealed: $revealed, focused: $focused)
                .frame(maxWidth: 220)
            RevealButton(title: title, revealed: Binding(get: { revealed }, set: { show in
                if show, text.isEmpty, let value = saved?() { text = value }
                revealed = show && !text.isEmpty
            })) { text }
            .opacity(text.isEmpty && saved == nil ? 0.3 : 1)
            .disabled(text.isEmpty && saved == nil)
        }
        .onAppear { if revealed, text.isEmpty, let value = saved?() { text = value } }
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

/// Draws the text over the field it covers, in a window that is left out of
/// screenshots, recordings and screen sharing.
private struct SecretText: NSViewRepresentable {
    let text: String
    let trailing: Bool

    func makeNSView(context: Context) -> SecretTextAnchor { SecretTextAnchor() }
    func updateNSView(_ view: SecretTextAnchor, context: Context) {
        view.canvas.text = text
        view.canvas.trailing = trailing
        view.sync()
    }
    static func dismantleNSView(_ view: SecretTextAnchor, coordinator: ()) { view.close() }
}

/// Marks the place of the field and keeps the window with the letters over it.
private final class SecretTextAnchor: NSView {
    let canvas = SecretTextCanvas()
    private var panel: NSPanel?
    private var timer: Timer?
    private weak var editor: NSTextView?
    private var selection: [NSAttributedString.Key: Any]?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { close(); return }
        // The window may still be on its way to the screen, so the timer starts now.
        if timer == nil {
            let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        sync()
    }

    /// The field scrolls, the sheet moves, the text grows: every frame the letters are put
    /// where the field has its (invisible) dots. It runs only while a value is shown.
    func sync() {
        guard let window, window.isVisible else { return }
        // Without clipping, visibleRect reaches beyond the view itself.
        let shown = visibleRect.intersection(bounds)
        guard !shown.isEmpty else { panel?.orderOut(nil); return }
        let panel = panel ?? open(over: window)
        let frame = window.convertToScreen(convert(shown, to: nil))
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        let field = field
        // While typing, the dots belong to the editor, which keeps the colour it started with.
        // In the dark theme selected text has a colour of its own.
        if let e = field?.currentEditor() as? NSTextView {
            if e !== editor { restoreEditor(); editor = e; selection = e.selectedTextAttributes }
            if e.textColor?.alphaComponent != 0 { e.textColor = .clear }
            if (e.selectedTextAttributes[.foregroundColor] as? NSColor)?.alphaComponent != 0 {
                e.selectedTextAttributes[.foregroundColor] = NSColor.clear
            }
        } else { restoreEditor() }
        canvas.place(under: field, in: self, shift: shown.origin)
    }

    private var field: NSSecureTextField? {
        guard let window, let root = window.contentView?.superview ?? window.contentView else { return nil }
        let mine = convert(bounds, to: nil).insetBy(dx: 2, dy: 2)
        func find(_ v: NSView) -> NSSecureTextField? {
            if let f = v as? NSSecureTextField, f.convert(f.bounds, to: nil).intersects(mine) { return f }
            for s in v.subviews { if let f = find(s) { return f } }
            return nil
        }
        return find(root)
    }

    private func open(over window: NSWindow) -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.animationBehavior = .none
        // Clicks go to the field below.
        p.ignoresMouseEvents = true
        // The point of the window: screenshots, recordings and screen sharing leave it out.
        // The sandbox, with its made-up links, can be asked to show it to a screenshot.
        let options = LaunchOptions.current
        p.sharingType = options.sandbox && options.revealCaptured ? .readOnly : .none
        p.contentView = canvas
        panel = p
        return p
    }

    /// The window has one editor for all its fields: the next one gets it as it was.
    private func restoreEditor() {
        if let editor {
            editor.textColor = .labelColor
            if let selection { editor.selectedTextAttributes = selection }
        }
        (editor, selection) = (nil, nil)
    }

    func close() {
        timer?.invalidate()
        timer = nil
        restoreEditor()
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        canvas.text = ""
    }
}

private final class SecretTextCanvas: NSView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    var trailing = false
    private var start = NSPoint.zero   // left end of the baseline
    private let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    override var isFlipped: Bool { true }
    // Only the field below speaks to assistive apps, and it says dots.
    override func isAccessibilityElement() -> Bool { false }

    func place(under field: NSSecureTextField?, in anchor: NSView, shift: NSPoint) {
        let height = font.ascender - font.descender
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        var p = NSPoint(x: trailing ? max(anchor.bounds.width - width - 2, 2) : 2, y: (anchor.bounds.height - height) / 2 + font.ascender)
        if let field {
            p.y = field.convert(NSPoint(x: 0, y: field.isFlipped ? field.firstBaselineOffsetFromTop : field.bounds.height - field.firstBaselineOffsetFromTop), to: anchor).y
            // While typing, the text lies where the editor has it, scrolled or not.
            if let editor = field.currentEditor() as? NSTextView, let layout = editor.layoutManager, layout.numberOfGlyphs > 0 {
                let line = layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
                let whole = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
                let glyph = layout.location(forGlyphAt: 0)
                let origin = editor.textContainerOrigin
                p = editor.convert(NSPoint(x: origin.x + whole.minX + glyph.x, y: origin.y + line.minY + glyph.y), to: anchor)
            }
        }
        p = NSPoint(x: p.x - shift.x, y: p.y - shift.y)
        if abs(p.x - start.x) > 0.1 || abs(p.y - start.y) > 0.1 { start = p; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        (text as NSString).draw(at: NSPoint(x: start.x, y: start.y - font.ascender),
                                withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
    }
}
