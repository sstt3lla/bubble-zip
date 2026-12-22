import BubbleZipCore
import SwiftUI

/// The Setup Assistant picture of the macOS Keychain alert, with the one
/// button the user should press, "Always Allow", lit up and pulsing while the
/// rest of the alert is quiet. A drawing, not a real alert: nothing in it can
/// be clicked, and VoiceOver reads one description instead of its parts.
///
/// Why it exists: Bubble Zip keeps proxy passwords and subscription links in
/// the login Keychain. "Allow" lets the app in once and asks again every time;
/// "Always Allow" asks once. Without this slide users press "Allow" and meet
/// the password prompt again and again.
struct KeychainPromptIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cardWidth: CGFloat = 372
    private static let primaryWidth: CGFloat = 128

    var body: some View {
        VStack(spacing: Theme.Gap.stackMd) {
            alert
            pointer
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Picture of the macOS password alert. The Always Allow button is highlighted: choose it."))
    }

    // MARK: The alert

    private var alert: some View {
        VStack(alignment: .leading, spacing: Theme.Gap.stackLg) {
            HStack(alignment: .top, spacing: Theme.Gap.inlineXl) {
                keyTile
                VStack(alignment: .leading, spacing: Theme.Gap.stackXs) {
                    Text(L("Bubble Zip wants to use your confidential information stored in “Bubble Zip” in your keychain."))
                        .font(Theme.Font.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("To allow this, enter the “login” keychain password."))
                        .font(Theme.Font.callout)
                        .foregroundStyle(Theme.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            passwordField
            buttons
        }
        .padding(Theme.Pad.card)
        .frame(width: cardWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous)
            .strokeBorder(Theme.glassBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 24, y: 12)
        .allowsHitTesting(false)
    }

    private var keyTile: some View {
        Icon("filled/key", size: 24)
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(LinearGradient(colors: [Color(hex: 0xA1A1A6), Color(hex: 0x6E6E73)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var passwordField: some View {
        HStack(spacing: Theme.Gap.inlineMd) {
            Text(L("Password:")).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
            Text(verbatim: "••••••••••")
                .font(Theme.Font.body)
                .foregroundStyle(Theme.labelPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Pad.fieldX)
                .padding(.vertical, Theme.Pad.fieldY)
                .background(Theme.fieldBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
                    .strokeBorder(Theme.separator, lineWidth: 1))
        }
    }

    /// In the order macOS draws them.
    private var buttons: some View {
        HStack(spacing: Theme.Gap.inlineMd) {
            alwaysAllow
            quietButton(L("Deny"))
            quietButton(L("Allow"))
        }
        .frame(maxWidth: .infinity)
    }

    private var alwaysAllow: some View {
        Text(L("Always Allow"))
            .font(Theme.Font.bodyMedium)
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.vertical, Theme.Pad.controlY)
            .frame(width: Self.primaryWidth)
            .background(Theme.accent, in: Capsule())
            .background { PulseRing(reduceMotion: reduceMotion) }
            .shadow(color: Theme.accent.opacity(0.35), radius: 10, y: 2)
    }

    private func quietButton(_ title: String) -> some View {
        Text(title)
            .font(Theme.Font.body)
            .foregroundStyle(Theme.labelPrimary.opacity(0.55))
            .lineLimit(1)
            .padding(.vertical, Theme.Pad.controlY)
            .frame(maxWidth: .infinity)
            .background(Theme.fillSecondary, in: Capsule())
            .opacity(0.8)
    }

    // MARK: The pointer under the lit button

    /// An arrow from below the first button, so the eye lands on it.
    private var pointer: some View {
        HStack {
            VStack(spacing: Theme.Gap.stackXxs) {
                Icon("filled/arrow-big-up", size: 18)
                Text(L("Click this one"))
                    .font(Theme.Font.calloutSemibold)
            }
            .foregroundStyle(Theme.accent)
            // Centered under the first button.
            .frame(width: Self.primaryWidth)
            Spacer()
        }
        .frame(width: cardWidth - 2 * Theme.Pad.card)
    }
}

/// A ring that grows out of the button and fades, over and over.
private struct PulseRing: View {
    let reduceMotion: Bool

    var body: some View {
        if reduceMotion {
            Capsule().strokeBorder(Theme.accent.opacity(0.45), lineWidth: 3).padding(-4)
        } else {
            PhaseAnimator([false, true]) { grown in
                Capsule()
                    .strokeBorder(Theme.accent.opacity(grown ? 0 : 0.55), lineWidth: 3)
                    .scaleEffect(x: grown ? 1.16 : 1, y: grown ? 1.5 : 1)
            } animation: { grown in
                grown ? .easeOut(duration: 1.3) : .easeIn(duration: 0.01)
            }
        }
    }
}
