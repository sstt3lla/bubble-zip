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

            // All four tabs stay alive: no rebuild of the whole tab on every
            // click (the lag). A tab is back at its top the next time it is shown.
            ZStack {
                ForEach(AppTab.allCases) { tab in
                    TabPage(isOn: model.selectedTab == tab,
                            resetKey: tab == .rules ? model.openRuleSetID : nil,
                            scrolled: { if tab == .rules { rulesScrolled = $0 } }) {
                        // Every section but Home starts with its name; an opened
                        // rule set has its own title.
                        VStack(alignment: .leading, spacing: Theme.Gap.section) {
                            if tab != .home && !(tab == .rules && model.openRuleSetID != nil) {
                                PageHeader(title: tab.title)
                            }
                            content(tab)
                        }
                    }
                }
            }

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

/// The large title of a section, as macOS shows it at the top of a page.
struct PageHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(Theme.Font.largeTitle)
            .foregroundStyle(Theme.labelPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One tab: its own scroll view. The one that leaves is gone at once (two pages
/// never show on top of each other); the new one fades in and rises a little.
struct TabPage<Content: View>: View {
    let isOn: Bool
    /// A change (another screen inside the tab) also goes back to the top.
    let resetKey: UUID?
    let scrolled: (Bool) -> Void
    @ViewBuilder let content: Content
    @State private var position = ScrollPosition(edge: .top)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                content
                    .padding(.horizontal, Theme.Pad.contentX)
                    .padding(.top, Theme.Pad.contentTop)
                    .padding(.bottom, Theme.Pad.contentBottom)
            }
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .scrollIndicators(.never)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 6 } action: { _, value in
            scrolled(value)
        }
        .safeAreaPadding(.top, Theme.Size.titlebar - 28)
        .transaction { $0.animation = nil }
        .opacity(isOn ? 1 : 0)
        .offset(y: isOn || reduceMotion ? 0 : 10)
        .animation(isOn ? .easeOut(duration: 0.18) : nil, value: isOn)
        .allowsHitTesting(isOn)
        .accessibilityHidden(!isOn)
        // Reset while hidden, so the jump is never seen.
        .onChange(of: isOn) { _, on in if !on { position.scrollTo(edge: .top) } }
        .onChange(of: resetKey) { position.scrollTo(edge: .top) }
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
/// Hidden, it is a small glass pill at the left edge with one dot per tab, in the
/// colors of the icons, so it shows which tab is open. When the pointer reaches
/// the edge the same glass capsule grows out of the pill into the full rail, like
/// a drop of liquid: one shape whose size changes under a bouncy spring (it
/// overshoots a little and settles). Each dot turns into its icon on the way,
/// moving out from the middle under the same spring, so the icons spread evenly
/// up and down. It hides again shortly after the pointer leaves.
struct TabRail: View {
    @Binding var selection: AppTab
    @State private var shown = false
    @State private var hideTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var count: Int { AppTab.allCases.count }
    private var barHeight: CGFloat {
        CGFloat(count) * Theme.Size.railItem + CGFloat(count - 1) * Theme.Gap.stackXxs + 8
    }

    /// Distance of an item from the middle of the capsule: as a dot or as an icon.
    private func offset(_ index: Int) -> CGFloat {
        let step = shown ? Theme.Size.railItem + Theme.Gap.stackXxs : Theme.Size.railDot + Theme.Size.railDotGap
        return (CGFloat(index) - CGFloat(count - 1) / 2) * step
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
                    indicator
                    ForEach(Array(AppTab.allCases.enumerated()), id: \.element) { index, tab in
                        item(tab).offset(y: offset(index))
                    }
                }
                .frame(width: shown ? Theme.Size.railWidth : Theme.Size.railHandleWidth,
                       height: shown ? barHeight : Theme.Size.railHandleHeight)
                .clipShape(Capsule())
                .glassEffect(.regular, in: Capsule())
            }
            // The small pill needs a light shadow to be seen on a plain background.
            .shadow(color: .black.opacity(shown ? 0.16 : 0.14), radius: shown ? 15 : 4, y: shown ? 8 : 1)
            .padding(.leading, shown ? Theme.Pad.railInset : Theme.Pad.railHandleInset)
            .onHover { inside in inside ? show() : scheduleHide() }
        }
        .frame(maxHeight: .infinity)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.62), value: shown)
        // ⌘1–⌘4 flash the rail so the user sees where they are.
        .onChange(of: selection) { _, _ in if !shown { show(); scheduleHide(after: 0.9) } }
    }

    /// The white capsule behind the open tab's icon. It moves by index: nothing is
    /// inserted or removed.
    private var indicator: some View {
        let index = AppTab.allCases.firstIndex(of: selection) ?? 0
        return Capsule()
            .fill(Theme.selectedSegment)
            .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
            .frame(width: Theme.Size.railItemWidth, height: Theme.Size.railItem)
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : Theme.Size.railDot / Theme.Size.railItemWidth)
            .offset(y: offset(index))
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: index)
    }

    /// A dot and an icon in one place: one fades into the other while both grow
    /// (or shrink) together.
    private func item(_ tab: AppTab) -> some View {
        let on = selection == tab
        let color = on ? Theme.accent : Theme.labelSecondary
        return Button { selection = tab } label: {
            ZStack {
                Circle()
                    .fill(color)
                    .frame(width: Theme.Size.railDot, height: Theme.Size.railDot)
                    // Never grows: a fading dot stretched to icon size showed as
                    // a gray disc behind every icon. It goes at once, and comes
                    // back only when the capsule has nearly closed.
                    .opacity(shown ? 0 : 1)
                    .animation(shown ? .easeOut(duration: 0.05) : .easeIn(duration: 0.1).delay(0.14), value: shown)
                Icon(tab.icon, size: 24)
                    .foregroundStyle(color)
                    .opacity(shown ? 1 : 0)
                    .scaleEffect(shown ? 1 : Theme.Size.railDot / 24)
            }
            .frame(width: Theme.Size.railItemWidth, height: Theme.Size.railItem)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(shown)
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(on ? .isSelected : [])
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
