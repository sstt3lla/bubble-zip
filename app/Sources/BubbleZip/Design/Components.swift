import SwiftUI
import BubbleZipCore

// Building blocks from DESIGN.md §5. System controls (Toggle, Picker, Button)
// are used as they are; these views only cover what macOS has no view for.

// MARK: - Section

struct SectionHeader: View {
    let title: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: Theme.Gap.inlineMd) {
            Text(title)
                .font(Theme.Font.headline)
                .foregroundStyle(Theme.labelPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .font(Theme.Font.bodyMedium)
                    .foregroundStyle(Theme.link)
            }
        }
        .padding(.horizontal, Theme.Pad.sectionHeaderX)
        .frame(minHeight: 28)
    }
}

/// A grouped Form section: rounded quaternary fill, rows separated by hairlines.
struct FormSection<Content: View>: View {
    var title: String?
    var actionTitle: String?
    var action: (() -> Void)?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Gap.stackSm) {
            if let title { SectionHeader(title: title, actionTitle: actionTitle, action: action) }
            VStack(spacing: 0) { content }
                .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
            if let footer {
                Text(footer)
                    .font(Theme.Font.subheadline)
                    .foregroundStyle(Theme.labelSecondary)
                    .padding(.horizontal, Theme.Pad.sectionHeaderX)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct RowDivider: View {
    var iconInset = false
    var body: some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(height: 1)
            .padding(.leading, iconInset ? Theme.Size.separatorIconInset : Theme.Pad.rowX)
    }
}

/// One row of a grouped section: optional icon tile, title, subtitle, accessory.
struct FormRow<Accessory: View>: View {
    var title: String
    var subtitle: String?
    var icon: String?
    var tint: Color = Theme.blue
    var dimmed = false
    var titleColor: Color = Theme.labelPrimary
    /// A tag pressed to the title (the IP score in Connections).
    var titleTag: AnyView? = nil
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: Theme.Gap.inlineLg) {
            if let icon { IconTile(icon: icon, tint: tint) }
            VStack(alignment: .leading, spacing: Theme.Gap.stackXxs) {
                HStack(spacing: Theme.Gap.inlineSm) {
                    Text(title)
                        .font(Theme.Font.body)
                        .foregroundStyle(titleColor)
                    if let titleTag { titleTag }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.Font.subheadline)
                        .foregroundStyle(Theme.labelSecondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory
        }
        .opacity(dimmed ? 0.45 : 1)
        .padding(.horizontal, Theme.Pad.rowX)
        .padding(.vertical, subtitle?.isEmpty == false ? Theme.Pad.rowYTwoLine : Theme.Pad.rowY)
        .frame(minHeight: 40)
        .contentShape(Rectangle())
    }
}

extension FormRow where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, icon: String? = nil, tint: Color = Theme.blue, dimmed: Bool = false) {
        self.init(title: title, subtitle: subtitle, icon: icon, tint: tint, dimmed: dimmed) { EmptyView() }
    }
}

// MARK: - Small views

struct IconTile: View {
    enum Size { case sm, md, lg }
    let icon: String
    var tint: Color = Theme.blue
    var size: Size = .sm

    var body: some View {
        let (box, glyph, radius): (CGFloat, CGFloat, CGFloat) = switch size {
        case .sm: (Theme.Size.iconTileSm, 14, Theme.Radius.field)
        case .md: (Theme.Size.iconTileMd, 16, Theme.Radius.iconTile)
        case .lg: (40, 22, 10)
        }
        Icon(icon, size: glyph)
            .foregroundStyle(.white)
            .frame(width: box, height: box)
            .background(tint, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

enum LatencyState: Equatable {
    case value(Int)
    case notInUse
    case timeout
    case testing
    case custom(String, Color)
}

/// good < 800 ms, fair 800–1499 ms, poor ≥ 1500 ms (sing-box for Apple bands).
struct LatencyLabel: View {
    let state: LatencyState

    var body: some View {
        HStack(spacing: Theme.Gap.inlineXs) {
            if state == .testing {
                ProgressView().controlSize(.mini).frame(width: 8, height: 8)
            } else {
                Circle().fill(color).frame(width: 8, height: 8)
            }
            Text(text)
                .font(Theme.Font.subheadline)
                .foregroundStyle(Theme.labelSecondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }

    var text: String {
        switch state {
        case .value(let ms): L("\(ms) ms")
        case .notInUse: L("Not in use")
        case .timeout: L("Timeout")
        case .testing: L("Testing")
        case .custom(let s, _): s
        }
    }

    var color: Color {
        switch state {
        case .value(let ms): ms < 800 ? Theme.green : (ms < 1500 ? Theme.orange : Theme.red)
        case .notInUse, .timeout, .testing: Theme.gray
        case .custom(_, let c): c
        }
    }
}

struct StatusTag: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: Theme.Gap.inlineXs) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(Theme.Font.subheadlineSemibold).foregroundStyle(Theme.labelPrimary)
        }
        .padding(.horizontal, Theme.Pad.tagX)
        .padding(.vertical, Theme.Pad.tagY)
        .background(color.opacity(0.12), in: Capsule())
    }
}

/// Where a rule sends traffic: a tinted capsule with a dot.
struct RouteTag: View {
    let title: String
    let color: Color
    var icon: String?

    var body: some View {
        HStack(spacing: Theme.Gap.inlineXs) {
            if let icon { Icon(icon, size: 10).foregroundStyle(color) }
            else { Circle().fill(color).frame(width: 7, height: 7) }
            Text(title).font(Theme.Font.subheadlineSemibold).foregroundStyle(Theme.labelPrimary)
        }
        .padding(.horizontal, Theme.Pad.tagX)
        .padding(.vertical, Theme.Pad.tagY)
        .background(color.opacity(color == Theme.labelTertiary ? 0.5 : 0.14), in: Capsule())
        .background(Theme.fillTertiary.opacity(color == Theme.labelTertiary ? 1 : 0), in: Capsule())
    }
}

/// The one mark of "in use" in every list: a white check on a blue circle.
/// Where a mark can be taken off, the empty place is a ring.
struct CheckMark: View {
    var on = true

    var body: some View {
        ZStack {
            if on {
                Circle().fill(Theme.accent)
                Icon("outline/check", size: 10).foregroundStyle(.white)
            } else {
                Circle().strokeBorder(Theme.labelTertiary, lineWidth: 1.5)
            }
        }
        .frame(width: 18, height: 18)
        .contentShape(Circle())
    }
}

/// A checkbox that looks like `CheckMark`; the label, if any, is before it.
struct CheckMarkToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.Gap.inlineLg) {
            configuration.label
            CheckMark(on: configuration.isOn)
        }
        .contentShape(Rectangle())
        .onTapGesture { configuration.isOn.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(configuration.isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { configuration.isOn.toggle() }
    }
}

struct Chevron: View {
    var down = false
    var body: some View {
        Icon(down ? "outline/chevron-down" : "outline/chevron-right", size: 14)
            .foregroundStyle(Theme.labelTertiary)
    }
}

/// Native capsule buttons as in the mockups.
extension View {
    func capsuleButton(prominent: Bool = false, destructive: Bool = false) -> some View {
        modifier(CapsuleButtonModifier(prominent: prominent, destructive: destructive))
    }
}

struct CapsuleButtonModifier: ViewModifier {
    let prominent: Bool
    let destructive: Bool

    func body(content: Content) -> some View {
        if prominent || destructive {
            content
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(destructive ? Theme.red : Theme.accent)
        } else {
            content
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
    }
}

/// A trailing menu picker as in the rows (`Main Proxy ⌃⌄`).
struct RowPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
    }
}

struct IssueBannerView: View {
    let issue: Issue
    var onTurnOff: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onAction: () -> Void

    var body: some View {
        let color = issue.canDismiss && issue.severity == .info ? Theme.gray : issue.severity.color
        HStack(alignment: .center, spacing: Theme.Gap.inlineLg) {
            Icon(issue.severity.icon, size: 16).foregroundStyle(color)
            VStack(alignment: .leading, spacing: Theme.Gap.stackXxs) {
                Text(issue.title).font(Theme.Font.calloutSemibold).foregroundStyle(Theme.labelPrimary)
                if !issue.message.isEmpty {
                    Text(issue.message).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if issue.offersTurnOff, let onTurnOff {
                Button(L("Turn Off…"), action: onTurnOff).capsuleButton().controlSize(.regular)
            }
            if let title = issue.actionTitle {
                Button(title, action: onAction).capsuleButton().controlSize(.regular)
            }
            if issue.canDismiss, let onDismiss {
                Button(action: onDismiss) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.labelSecondary)
                    .help(L("Close this note"))
                    .accessibilityLabel(L("Close this note"))
            }
        }
        .padding(Theme.Pad.banner)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

extension Issue.Severity {
    var color: Color {
        switch self {
        case .danger: Theme.red
        case .warning: Theme.orange
        case .info: Theme.blue
        }
    }

    var icon: String {
        switch self {
        case .danger: "filled/alert-circle"
        case .warning: "filled/alert-triangle"
        case .info: "filled/info-circle"
        }
    }
}

/// Mono field with a key icon for links that carry secrets (AddConnectionSheet,
/// Setup Assistant, Edit Subscription). Typing shows dots; at rest it shows
/// a masked version; the eye shows the full link in place (see Secrets.swift).
struct LinkField: View {
    @Binding var text: String
    var prompt: String
    @State private var revealed = LaunchOptions.current.sandbox && LaunchOptions.current.reveal
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.Gap.inlineMd) {
            Icon("filled/key", size: 14).foregroundStyle(Theme.labelSecondary)
            ZStack(alignment: .leading) {
                SecretInput(text: $text, prompt: prompt, revealed: $revealed, focused: $focused)
                    .opacity(focused || revealed || text.isEmpty ? 1 : 0)
                if !focused && !revealed && !text.isEmpty {
                    Text(LinkMask.mask(text))
                        .font(Theme.Font.mono)
                        .foregroundStyle(Theme.labelPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .allowsHitTesting(false)
                }
            }
            if !text.isEmpty {
                RevealButton(title: L("Link"), revealed: $revealed) { text }
            }
        }
        .padding(.horizontal, Theme.Pad.fieldX)
        .padding(.vertical, Theme.Pad.fieldY + 1)
        .background(Theme.fieldBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Color(nsColor: .separatorColor), lineWidth: focused ? 2 : 1)
        )
        .onTapGesture { focused = true }
        .onAppear { if text.isEmpty { focused = true } }
    }
}

enum LinkMask {
    static let dots = "••••••"

    /// 185.143.0.12 → 185.143.xxx.12; other hosts unchanged.
    static func host(_ h: String) -> String {
        ProxyConnection(name: "", host: h, port: 0).maskedHost
    }

    /// `socks5://alex:pass@185.143.0.12:1080` → `socks5://a•••:••••••@185.143.xxx.12:1080`;
    /// `https://x/sub/token` → `https://x/sub/••••••••`; vless links keep only host and name.
    static func mask(_ s: String) -> String {
        func hostPort(_ hp: Substring) -> String {
            guard let c = hp.lastIndex(of: ":") else { return host(String(hp)) }
            return host(String(hp[..<c])) + hp[c...]
        }
        func user(_ u: Substring) -> String { u.isEmpty ? "" : String(u.prefix(1)) + "•••" }
        if let r = s.range(of: "://") {
            let scheme = String(s[..<r.upperBound])
            var rest = String(s[r.upperBound...])
            var tail = ""
            if let q = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) {
                tail = rest[q] == "#" ? String(rest[q...]) : "?\(dots)"
                rest = String(rest[..<q])
            }
            if let at = rest.lastIndex(of: "@") {
                let userinfo = rest[..<at]
                let hp = rest[rest.index(after: at)...]
                let u = userinfo.firstIndex(of: ":").map { "\(user(userinfo[..<$0])):\(dots)" } ?? dots
                return scheme + u + "@" + hostPort(hp) + tail
            }
            var parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if let first = parts.first { parts[0] = hostPort(Substring(first)) }
            if parts.count > 1, let last = parts.last, !last.isEmpty { parts[parts.count - 1] = "••••••••" }
            return scheme + parts.joined(separator: "/") + tail
        }
        if let at = s.lastIndex(of: "@") {
            let userinfo = s[..<at]
            let u = userinfo.firstIndex(of: ":").map { "\(user(userinfo[..<$0])):\(dots)" } ?? dots
            return u + "@" + hostPort(s[s.index(after: at)...])
        }
        return hostPort(Substring(s))
    }
}
