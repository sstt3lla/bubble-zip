import AppKit
import SwiftUI
import Testing
@testable import BubbleZip
@testable import BubbleZipCore

/// Setup Assistant: the step with the link is left and opened again with Back.
@MainActor
@Suite(.serialized) struct SetupBackTests {
    @Observable final class Page {
        var shown = true
        var state: ConnectionPreview.State = .idle { didSet { history.append(state) } }
        @ObservationIgnored var history: [ConnectionPreview.State] = []
        var isLoaded: Bool { if case .loaded(let l) = state { !l.servers.isEmpty } else { false } }
    }

    struct Host: View {
        @Bindable var page: Page
        let link: String
        var body: some View {
            VStack {
                if page.shown {
                    ConnectionPreview(link: link, scheme: .constant(.socks5), name: .constant(""), nameEdited: .constant(false),
                                      interval: .constant(.hour1), state: $page.state)
                }
            }
            .frame(width: 500, height: 400)
        }
    }

    private func open(_ page: Page, delay: Duration) -> (NSWindow, SandboxEngine) {
        var options = LaunchOptions()
        options.sandbox = true
        options.sandboxDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("bz-back-\(UUID().uuidString)")
        let model = AppModel(options: options)
        let engine = model.engine as! SandboxEngine
        engine.delay = delay
        // Never ordered in: nothing appears on the screen.
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 500, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(page: page, link: "https://lumen.example/sub/token").environment(model))
        window.contentView?.layoutSubtreeIfNeeded()
        return (window, engine)
    }

    private func wait(_ done: () -> Bool) async {
        for _ in 0..<80 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func backKeepsTheServersThatWereFound() async throws {
        let page = Page()
        let (window, engine) = open(page, delay: .milliseconds(20))
        defer { window.close(); try? FileManager.default.removeItem(at: engine.directory) }
        await wait { page.isLoaded }
        try #require(page.isLoaded)
        page.shown = false
        try await Task.sleep(for: .milliseconds(200))
        page.history = []
        page.shown = true
        try await Task.sleep(for: .milliseconds(200))
        #expect(page.isLoaded, "Continue must stay on after Back")
        #expect(page.history.isEmpty, "The subscription is not downloaded again")
    }

    @Test func backDuringTheDownloadStillEndsWithServers() async throws {
        let page = Page()
        let (window, engine) = open(page, delay: .milliseconds(600))
        defer { window.close(); try? FileManager.default.removeItem(at: engine.directory) }
        await wait { page.state == .loading }
        try await Task.sleep(for: .milliseconds(500))   // the download has started
        page.shown = false
        try await Task.sleep(for: .milliseconds(200))
        #expect(!page.history.contains { if case .failed = $0 { true } else { false } }, "A cancelled download is not an error")
        page.shown = true
        await wait { page.isLoaded }
        #expect(page.isLoaded)
    }
}
