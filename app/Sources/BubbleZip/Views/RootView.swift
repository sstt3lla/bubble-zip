import SwiftUI
import BubbleZipCore

/// The main window: glow at the top, the selected tab, the floating glass tab bar.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var rulesScrolled = false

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
                    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 6 } action: { _, scrolled in
                        if tab == .rules { rulesScrolled = scrolled }
                    }
                    .safeAreaPadding(.top, Theme.Size.titlebar - 28)
                    .opacity(on ? 1 : 0)
                    .allowsHitTesting(on)
                    .accessibilityHidden(!on)
                }
            }
            .transaction { $0.animation = nil }

            TabRail(selection: $model.selectedTab)

            // The way back from an opened rule set, where it always was, but pinned:
            // always in view and always clickable. Once the page scrolls under it,
            // it gets a soft glass backing so the text does not run into it.
            if model.selectedTab == .rules, model.openRuleSetID != nil {
                RulesBackLink(backed: rulesScrolled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 72)
                    .padding(.leading, Theme.Pad.contentX)
                    .ignoresSafeArea()
            }

            HStack(spacing: Theme.Gap.inlineMd) {
                if model.isSandbox { SandboxBadge() }
                LanguageSwitch()
                HelpButton()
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
                Alert(title: Text(a.title), message: Text(a.message), dismissButton: .default(Text(L("OK"))))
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

/// "‹ Rules" as it was (blue chevron and text), leaving an opened rule set.
struct RulesBackLink: View {
    let backed: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.openRuleSetID = nil
        } label: {
            HStack(spacing: 2) {
                Icon("outline/chevron-left", size: 14)
                Text(L("Rules")).font(Theme.Font.bodyMedium)
            }
            .foregroundStyle(Theme.link)
            .padding(.horizontal, backed ? 10 : 0)
            .padding(.vertical, backed ? 4 : 0)
            .background { if backed { Capsule().fill(.regularMaterial) } }
            .padding(.leading, backed ? -10 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("[", modifiers: .command)
        .animation(.smooth(duration: 0.2), value: backed)
        .help(L("Back to Rules"))
        .accessibilityLabel(L("Back to Rules"))
    }
}

/// Navigation rail (Figma `TabBar`, HomeView/mixed 83:14090): a vertical
/// Liquid Glass capsule with icons only.
///
/// Hidden, it is a thin gray handle at the left edge. When the pointer reaches
/// the edge the same glass capsule grows out of the handle into the full rail,
/// like a drop of liquid: one shape whose size changes under a bouncy spring
/// (it overshoots a little and settles), scaled evenly, never turned. The icons
/// fade in once it is wide enough. It hides again shortly after the pointer leaves.
struct TabRail: View {
    @Binding var selection: AppTab
    @State private var shown = false
    @State private var hideTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var barHeight: CGFloat {
        CGFloat(AppTab.allCases.count) * Theme.Size.railItem + CGFloat(AppTab.allCases.count - 1) * Theme.Gap.stackXxs + 8
    }

    var body: some View {
        ZStack(alignment: .leading) {
            // Hot zone at the left edge: reaching it shows the rail.
            Color.clear
                .frame(width: Theme.Size.railHotZone)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { $0 ? show() : scheduleHide() }
                .accessibilityHidden(true)

            GlassEffectContainer {
                ZStack {
                    // The handle: what the capsule is while hidden.
                    Capsule().fill(Theme.labelTertiary).opacity(shown ? 0 : 1)
                    bar
                        .frame(width: Theme.Size.railWidth, height: barHeight)
                        // The icons sit at their final places and are scaled with the
                        // capsule (same spring as its size), so they grow and warp with
                        // it instead of sliding in from an edge.
                        .scaleEffect(x: shown ? 1 : Theme.Size.railHandleWidth / Theme.Size.railWidth,
                                     y: shown ? 1 : Theme.Size.railHandleHeight / barHeight)
                        .opacity(shown ? 1 : 0)
                        .animation(.easeOut(duration: shown ? 0.2 : 0.1).delay(shown ? 0.03 : 0), value: shown)
                        .allowsHitTesting(shown)
                }
                .frame(width: shown ? Theme.Size.railWidth : Theme.Size.railHandleWidth,
                       height: shown ? barHeight : Theme.Size.railHandleHeight)
                .clipShape(Capsule())
                .glassEffect(.regular, in: Capsule())
            }
            .shadow(color: .black.opacity(shown ? 0.16 : 0), radius: 15, y: 8)
            .padding(.leading, shown ? Theme.Pad.railInset : Theme.Pad.railHandleInset)
            .onHover { inside in inside ? show() : scheduleHide() }
        }
        .frame(maxHeight: .infinity)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.5, dampingFraction: 0.6), value: shown)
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
            .help(L("Sandbox: a simulated Mac. Nothing on this computer is changed."))
            .accessibilityLabel(L("Sandbox"))
    }
}
