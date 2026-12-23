import AppKit
import SwiftUI
import Testing
@testable import BubbleZip

@MainActor @Observable private final class Probe {
    var text = ""
    var revealed = false
    var focus = false
}

private struct Host: View {
    @Bindable var probe: Probe
    let trailing: Bool
    @FocusState private var focused: Bool

    var body: some View {
        SecretInput(text: $probe.text, prompt: "Unchanged", trailing: trailing, revealed: $probe.revealed, focused: $focused)
            .frame(width: 220)
            .padding(30)
            .onChange(of: probe.focus) { _, on in focused = on }
    }
}

/// The caret belongs to the secure field, the letters are drawn above it. They
/// agree only while every dot is exactly as wide as a letter.
@MainActor @Suite(.serialized) struct SecretCaretTests {
    private static let letter = ("m" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]).width

    /// How far the caret is from the letters at the end of the text, in points.
    private func drift(_ editor: NSTextView) throws -> CGFloat {
        let layout = try #require(editor.layoutManager)
        let last = layout.numberOfGlyphs - 1
        try #require(last > 0)
        let width = layout.location(forGlyphAt: last).x - layout.location(forGlyphAt: 0).x
        return abs(width - CGFloat(last) * Self.letter)
    }

    enum Way: CaseIterable { case shownThenFocused, focusedThenShown, savedValueIntoFocusedField, typedThenShown, shownWhileTyping, hiddenAndShownAgain }

    @Test(arguments: Way.allCases, [true, false])
    func theCaretStaysWithTheLetters(_ way: Way, trailing: Bool) async throws {
        _ = NSApplication.shared
        let probe = Probe()
        let window = NSWindow(contentRect: NSRect(x: -3000, y: 200, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(probe: probe, trailing: trailing))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func settle() async { try? await Task.sleep(for: .milliseconds(120)) }
        func editor() throws -> NSTextView { try #require(window.firstResponder as? NSTextView) }
        func type(_ s: String) async throws {
            for c in s {
                try editor().insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0))
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
        await settle()
        switch way {
        case .shownThenFocused:
            probe.text = "secret-123"; probe.revealed = true; await settle(); probe.focus = true
        case .focusedThenShown:
            probe.text = "secret-123"; await settle(); probe.focus = true; await settle(); probe.revealed = true
        case .savedValueIntoFocusedField:
            probe.focus = true; await settle(); probe.text = "secret-123"; probe.revealed = true
        case .typedThenShown:
            probe.focus = true; await settle(); try await type("secret-123"); probe.revealed = true
        case .shownWhileTyping:
            probe.focus = true; await settle(); try await type("se"); probe.revealed = true; await settle(); try await type("cret-123")
        case .hiddenAndShownAgain:
            probe.focus = true; await settle(); try await type("secret-123")
            for on in [true, false, true] { probe.revealed = on; await settle() }
        }
        await settle()
        #expect(probe.text == "secret-123")
        #expect(try drift(editor()) < 0.5)
    }
}
