import AppKit
import CoreImage
import BubbleZipCore
import SwiftUI

/// What the Support popup offers; read from `Resources/Support/support.json`.
struct SupportConfig: Decodable {
    struct Currency: Decodable, Hashable, Identifiable {
        var id: String
        var title: String
        var address: String
        var uri: String?
        var qrImage: String?

        /// What the QR code holds, or nil while the address is not set yet.
        func payload(amountUSD: Int) -> String? {
            guard !address.isEmpty else { return nil }
            return (uri ?? "{address}")
                .replacingOccurrences(of: "{address}", with: address)
                .replacingOccurrences(of: "{amount}", with: String(amountUSD))
        }
    }

    var title: String
    var message: String
    var amountsUSD: [Int]
    var defaultAmountUSD: Int?
    var currencies: [Currency]

    static var fallback: SupportConfig { SupportConfig(title: L("Support Bubble Zip"), message: "", amountsUSD: [5, 10, 20, 50],
                                        defaultAmountUSD: 10, currencies: []) }

    static func load() -> SupportConfig {
        guard let url = IconCache.bundle.url(forResource: "support", withExtension: "json", subdirectory: "Support"),
              let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(SupportConfig.self, from: data) else { return .fallback }
        return c
    }

    static func image(named name: String) -> NSImage? {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        return IconCache.bundle.url(forResource: base, withExtension: ext.isEmpty ? "png" : ext, subdirectory: "Support")
            .flatMap(NSImage.init(contentsOf:))
    }
}

/// Secondary capsule button at the top right of the window.
struct SupportButton: View {
    @State private var open = false

    var body: some View {
        Button(L("Support project")) { open = true }
            .capsuleButton()
            .controlSize(.small)
            .sheet(isPresented: $open) { SupportSheet() }
    }
}

struct SupportSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let config = SupportConfig.load()
    @State private var amount = 10
    @State private var currencyID = ""

    private var currency: SupportConfig.Currency? {
        config.currencies.first { $0.id == currencyID } ?? config.currencies.first
    }

    var body: some View {
        SheetScaffold(title: config.title, message: config.message.isEmpty ? nil : config.message) {
            VStack(spacing: Theme.Gap.stackLg) {
                Picker(L("Amount"), selection: $amount) {
                    ForEach(config.amountsUSD, id: \.self) { Text(verbatim: "$\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                qr
                    .frame(width: 180, height: 180)
                    .frame(maxWidth: .infinity)

                FormSection {
                    FormRow(title: L("Currency")) {
                        if config.currencies.isEmpty {
                            Text(L("None yet")).foregroundStyle(Theme.labelTertiary)
                        } else {
                            RowPicker(selection: $currencyID, options: config.currencies.map { ($0.id, $0.title) })
                        }
                    }
                    RowDivider()
                    FormRow(title: L("Address")) {
                        Text(verbatim: currency?.address.isEmpty == false ? currency!.address : L("Coming soon"))
                            .font(Theme.Font.mono)
                            .foregroundStyle(currency?.address.isEmpty == false ? Theme.labelSecondary : Theme.labelTertiary)
                            .lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
            }
        } footer: {
            Button(L("Copy Address")) {
                guard let a = currency?.address, !a.isEmpty else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(a, forType: .string)
            }
            .buttonStyle(.plain).foregroundStyle(Theme.link).font(Theme.Font.bodyMedium)
            .disabled(currency?.address.isEmpty != false)
            Spacer()
            Button(L("Done")) { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        }
        .onAppear {
            amount = config.defaultAmountUSD.flatMap { config.amountsUSD.contains($0) ? $0 : nil } ?? config.amountsUSD.first ?? 10
            currencyID = config.currencies.first?.id ?? ""
        }
    }

    @ViewBuilder private var qr: some View {
        if let name = currency?.qrImage, let img = SupportConfig.image(named: name) {
            Image(nsImage: img).resizable().interpolation(.none).scaledToFit()
        } else if let payload = currency?.payload(amountUSD: amount), let img = QRCode.image(payload) {
            Image(nsImage: img).resizable().interpolation(.none).scaledToFit()
                .padding(10)
                .background(.white, in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
        } else {
            // Placeholder until the final build gets real addresses.
            VStack(spacing: Theme.Gap.stackSm) {
                Icon("outline/qrcode", size: 40).foregroundStyle(Theme.labelTertiary)
                Text(L("QR code coming soon")).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.fillQuaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.section, style: .continuous)
                .strokeBorder(Theme.separator, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
        }
    }
}

enum QRCode {
    static func image(_ text: String) -> NSImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}
