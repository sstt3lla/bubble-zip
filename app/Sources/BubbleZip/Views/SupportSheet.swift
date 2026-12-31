import AppKit
import BubbleZipCore
import SwiftUI

extension SupportConfig {
    static var fallback: SupportConfig {
        SupportConfig(title: L("Support Bubble Zip"),
                      message: L("Bubble Zip is free. If it helps you, you can support its development by card or with crypto."),
                      amountsUSD: [5, 10, 20, 50], defaultAmountUSD: 10, currencies: [])
    }

    static func load() -> SupportConfig {
        guard let url = IconCache.bundle.url(forResource: "support", withExtension: "json", subdirectory: "Support"),
              let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(SupportConfig.self, from: data) else { return .fallback }
        return c
    }
}

/// Primary (blue) capsule button at the top right of the window.
struct SupportButton: View {
    @State private var open = false
    @Environment(AppModel.self) private var model

    var body: some View {
        Button(L("Support project")) { open = true }
            .capsuleButton(prominent: true)
            .controlSize(.small)
            .sheet(isPresented: $open) { SupportSheet() }
            // `--sheet support` opens it for screenshots.
            .onAppear { if model.options.sheet == "support" { open = true } }
    }
}

extension View {
    /// The round cross in the corner of a sheet without a footer.
    func cornerClose(_ close: @escaping () -> Void) -> some View {
        overlay(alignment: .topTrailing) {
            Button(action: close) {
                Icon("filled/x", size: 12)
                    .foregroundStyle(Theme.labelSecondary)
                    .frame(width: 24, height: 24)
                    .background(Theme.fillTertiary, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .padding(12)
            .help(L("Close"))
            .accessibilityLabel(L("Close"))
        }
    }
}

struct SupportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    private let config = SupportConfig.load()
    /// Nil is "Custom": the sender chooses the amount in the wallet.
    @State private var amount: Int?
    @State private var currencyID = ""
    @State private var copied = false
    @State private var copiedReset: Task<Void, Never>?
    @State private var copyHovered = false

    /// The address and the idle copy icon.
    private static let quiet = Color.black.opacity(0.4)

    private var currency: SupportConfig.Currency? {
        config.currencies.first { $0.id == currencyID } ?? config.currencies.first
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: Theme.Gap.stackXs) {
                Text(verbatim: LKey(config.title)).font(Theme.Font.title2).foregroundStyle(Theme.labelPrimary)
                if !config.message.isEmpty {
                    Text(verbatim: LKey(config.message)).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)

            payCard
            if let card = config.cardURL {
                Button(L("Pay by card or SBP in Telegram")) { model.open(card) }.capsuleButton()
            }
        }
        .padding(.horizontal, Theme.Pad.sheetX)
        .padding(.top, 32)
        .padding(.bottom, 24)
        .frame(width: 380)
        .cornerClose { dismiss() }
        .onAppear {
            currencyID = config.currencies.first?.id ?? ""
            amount = currency?.amountURI == nil ? nil : config.defaultAmountUSD
        }
        .onChange(of: currencyID) {
            if currency?.amountURI == nil { amount = nil }
            copied = false
        }
    }

    /// Narrow sums and a wide "Custom". The system segmented control is wider than the
    /// window here and would push the whole block past its edges.
    private var amountChoice: some View {
        HStack(spacing: 6) {
            ForEach(config.amountsUSD.map { Int?.some($0) } + [nil], id: \.self) { value in
                let on = amount == value
                Button { amount = value } label: {
                    Text(verbatim: value.map { "$\($0)" } ?? L("Custom"))
                        .font(Theme.Font.bodyMedium)
                        .foregroundStyle(on ? Color.white : Theme.labelPrimary)
                        .frame(minWidth: 46, maxWidth: value == nil ? .infinity : 46, minHeight: 28)
                        .background(on ? Theme.accent : Theme.fillTertiary, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var currencyMenu: some View {
        if let currency {
            Menu {
                ForEach(config.currencies) { c in
                    Button { currencyID = c.id } label: { currencyLabel(c) }
                }
            } label: {
                HStack(spacing: 6) {
                    currencyLabel(currency)
                    Icon("outline/chevron-down", size: 12).foregroundStyle(Theme.labelSecondary)
                }
                .font(Theme.Font.bodyMedium)
                .foregroundStyle(Theme.labelPrimary)
                .padding(.leading, 6)
                .padding(.trailing, 10)
                .frame(height: 28)
                .background(Theme.fillTertiary, in: Capsule())
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        } else {
            Text(L("None yet")).foregroundStyle(Theme.labelTertiary)
        }
    }

    private func currencyLabel(_ c: SupportConfig.Currency) -> some View {
        HStack(spacing: 6) {
            if let icon = CoinIcon.image(c, size: 18) { Image(nsImage: icon).renderingMode(.original) }
            Text(c.title)
        }
    }

    /// Code, address and the choice on one grey card. The card stays light in
    /// dark mode too: the code is drawn straight on it and has to scan.
    /// Spacing grows from the inside out: 12 within a group, 16 to the card's
    /// edge, 20 between the groups, 24 above the code.
    private var payCard: some View {
        VStack(spacing: 20) {
            VStack(spacing: 20) {
                qr.frame(width: 216, height: 216)
                addressPill
            }
            choice
        }
        .padding(.top, 24)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(Color(white: 0.955), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .environment(\.colorScheme, .light)
    }

    private var choice: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L("Currency")).font(Theme.Font.body).foregroundStyle(Theme.labelPrimary)
                Spacer()
                currencyMenu
            }
            if currency?.amountURI != nil {
                // The title above: five choices do not fit beside it.
                VStack(alignment: .leading, spacing: Theme.Gap.stackSm) {
                    Text(L("Amount")).font(Theme.Font.body).foregroundStyle(Theme.labelPrimary)
                    amountChoice
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var addressPill: some View {
        HStack(spacing: 8) {
            let known = currency?.address.isEmpty == false
            Text(verbatim: known ? currency!.address : L("Coming soon"))
                .font(.system(size: 15, design: .monospaced))
                .foregroundStyle(Self.quiet)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Not selectable: a selected line re-cuts the address, and it
                // must never look as if it changed.
                .allowsHitTesting(false)
            Button(action: copy) {
                Icon(copied ? "filled/circle-check" : "filled/copy", size: 18)
                    .foregroundStyle(copied || copyHovered ? Color.black : Self.quiet)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { copyHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: copyHovered)
            .disabled(!known)
            .help(copied ? L("Copied") : L("Copy Address"))
            .accessibilityLabel(copied ? L("Copied") : L("Copy Address"))
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: 40)
        .background(Color.black.opacity(0.06), in: Capsule())
    }

    private func copy() {
        guard let a = currency?.address, !a.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(a, forType: .string)
        copied = true
        copiedReset?.cancel()
        copiedReset = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    @ViewBuilder private var qr: some View {
        if let currency, let payload = currency.payload(amountUSD: amount),
           let version = SupportQR.version(for: currency, amounts: config.amountsUSD),
           let grid = SupportQR.grid(payload, version: version) {
            SupportQRView(grid: grid)
                .overlay {
                    if let icon = CoinIcon.image(currency, size: 216 * SupportQR.logoShare) {
                        Image(nsImage: icon)
                    }
                }
        } else {
            VStack(spacing: Theme.Gap.stackSm) {
                Icon("outline/qrcode", size: 40).foregroundStyle(Theme.labelTertiary)
                Text(L("QR code coming soon")).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
            }
        }
    }
}
