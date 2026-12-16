import SwiftUI
import BubbleZipCore

/// The main window: glow at the top, the selected tab, the floating glass tab bar.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .leading) {
            Theme.windowBackground.ignoresSafeArea()
            WindowGlow(mood: model.palette)
                .ignoresSafeArea()

            // All four tabs stay alive and switch at once: no rebuild of the
            // whole tab on every click (the lag) and no fade-in from an empty
            // window (the blink). Scroll positions are kept too.
            ZStack {
                ForEach(AppTab.allCases) { tab in
                    let on = model.selectedTab == tab
                    ScrollView {
                        VStack(spacing: 0) {
                            content(tab)
                                .padding(.horizontal, Theme.Pad.contentX)
                                .padding(.top, Theme.Pad.contentTop)
                                .padding(.bottom, Theme.Pad.contentBottom)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.never)
                    .safeAreaPadding(.top, Theme.Size.titlebar - 28)
                    .opacity(on ? 1 : 0)
                    .allowsHitTesting(on)
                    .accessibilityHidden(!on)
                }
            }
            .transaction { $0.animation = nil }

            TabRail(selection: $model.selectedTab)

            HStack(spacing: Theme.Gap.inlineMd) {
                if model.isSandbox { SandboxBadge() }
                SupportButton()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, 10)
            .padding(.trailing, 16)
            .ignoresSafeArea()
        }
        // Fixed size (author, 2026-12-16): 540 × 600; long tabs scroll. The
        // sandbox can make it taller for full-length screenshots.
        // SwiftUI adds the title-bar safe area on top of this frame, so it is
        // taken off here and the window comes out at exactly 540 × 600.
        .frame(width: Theme.Size.windowWidth,
               height: (model.options.windowHeight ?? Theme.Size.windowHeight) - Theme.Size.titlebarSafeArea)
        .sheet(isPresented: $model.showUpdateSheet) { UpdateSheet() }
        .sheet(isPresented: $model.showCompatibility) { CompatibilitySheet() }
        .alert(item: $model.alert) { a in
            if let confirm = a.confirmTitle {
                Alert(title: Text(a.title), message: Text(a.message),
                      primaryButton: a.destructive ? .destructive(Text(confirm), action: { a.onConfirm?() })
                                                   : .default(Text(confirm), action: { a.onConfirm?() }),
                      secondaryButton: .cancel())
            } else {
                Alert(title: Text(a.title), message: Text(a.message), dismissButton: .default(Text("OK")))
            }
        }
        .background(KeyboardTabShortcuts(selection: $model.selectedTab))
        .background {
            Button("") { Task { await model.togglePause() } }
                .keyboardShortcut("p", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func content(_ tab: AppTab) -> some View {
        switch tab {
        case .home: HomeView()
        case .connections: ConnectionsView()
        case .rules: RulesTab()
        case .settings: SettingsView()
        }
    }
}

/// Navigation rail (Figma `TabBar`, HomeView/mixed 83:14090): a vertical
/// Liquid Glass capsule with icons only. Hidden by default: a thin gray handle
/// sits at the left edge, and the rail slides out when the pointer reaches
/// that edge, like the Dock; it hides again shortly after the pointer leaves.
struct TabRail: View {
    @Binding var selection: AppTab
    @State private var shown = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .leading) {
            // The handle.
            Capsule()
                .fill(Theme.labelTertiary)
                .frame(width: Theme.Size.railHandleWidth, height: Theme.Size.railHandleHeight)
                .padding(.leading, Theme.Pad.railHandleInset)
                .opacity(shown ? 0 : 1)
                .accessibilityHidden(true)

            // Hot zone at the left edge: reaching it shows the rail.
            Color.clear
                .frame(width: Theme.Size.railHotZone)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { $0 ? show() : scheduleHide() }
                .accessibilityHidden(true)

            bar
                .padding(.leading, Theme.Pad.railInset)
                .offset(x: shown ? 0 : -(Theme.Size.railWidth + Theme.Pad.railInset + 12))
                .scaleEffect(shown ? 1 : 0.92, anchor: .leading)
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(shown)
                .onHover { inside in inside ? show() : scheduleHide() }
        }
        .frame(maxHeight: .infinity)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: shown)
        // ⌘1–⌘4 flash the rail so the user sees where they are.
        .onChange(of: selection) { _, _ in if !shown { show(); scheduleHide(after: 0.9) } }
    }

    private var bar: some View {
        let index = AppTab.allCases.firstIndex(of: selection) ?? 0
        let step = Theme.Size.railItem + Theme.Gap.stackXxs
        return VStack(spacing: Theme.Gap.stackXxs) {
            ForEach(AppTab.allCases) { tab in
                let on = selection == tab
                Button { selection = tab } label: {
                    Icon(tab.icon, size: 24)
                        .foregroundStyle(on ? Theme.accent : Theme.labelSecondary)
                        .frame(width: Theme.Size.railItemWidth, height: Theme.Size.railItem)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(tab.title)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        // One indicator that moves by index: nothing is inserted or removed.
        .background(alignment: .top) {
            Capsule()
                .fill(Theme.selectedSegment)
                .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                .frame(width: Theme.Size.railItemWidth, height: Theme.Size.railItem)
                .offset(y: CGFloat(index) * step)
                .animation(.spring(response: 0.28, dampingFraction: 0.86), value: index)
        }
        .padding(4)
        .glassEffect(.regular, in: Capsule())
        .shadow(color: .black.opacity(0.16), radius: 15, y: 8)
    }

    private func show() {
        hideTask?.cancel()
        shown = true
    }

    private func scheduleHide(after delay: Double = 0.45) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            shown = false
        }
    }
}

/// ⌘1–⌘4 switch tabs.
struct KeyboardTabShortcuts: View {
    @Binding var selection: AppTab

    var body: some View {
        ZStack {
            ForEach(Array(AppTab.allCases.enumerated()), id: \.offset) { i, tab in
                Button("") { selection = tab }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 0, height: 0)
    }
}

/// Sandbox marker next to Support (the SANDBOX tag gave its place to Support).
struct SandboxBadge: View {
    var body: some View {
        Icon("outline/flask", size: 14)
            .foregroundStyle(Theme.orange)
            .frame(width: 24, height: 22)
            .background(Theme.orange.opacity(0.14), in: Capsule())
            .help("Sandbox: a simulated Mac. Nothing on this computer is changed.")
            .accessibilityLabel("Sandbox")
    }
}
