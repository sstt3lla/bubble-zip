import BubbleZipCore
import SwiftUI

/// Does the Mac look like it is in the proxy's country? Shows the difference and where
/// to change it. Nothing is changed for the user.
struct TipsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var report: IPPassport.Report? { model.data.activeProxy.flatMap { model.ipScore(proxy: $0.id) } }

    var body: some View {
        let rows = DeviceRegion.current.rows(country: report?.country, timezone: report?.timezone)
        SheetScaffold(title: L("This Mac and the proxy’s country"),
                      message: L("A proxy changes only your address. Sites and apps also see the time zone, region and language of the Mac. If they do not match the proxy’s country, it looks suspicious.")) {
            VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
                FormSection {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                        if i > 0 { RowDivider() }
                        FormRow(title: name(r.kind), subtitle: comparison(r)) {
                            Text(verdict(r.verdict)).font(Theme.Font.callout).foregroundStyle(color(r.verdict))
                        }
                    }
                }
                if report == nil {
                    note(nil, L("The proxy’s country is not known yet. Turn protection on and check the proxy on the Connections tab."))
                }
                ForEach(rows.filter { $0.verdict != .same }) { r in note(name(r.kind), howTo(r.kind)) }
                note(L("Location Services"), L("The Mac finds its place from nearby Wi-Fi networks, and the proxy does not change that. Turn it off: System Settings → Privacy & Security → Location Services. Find My and local weather stop working without it."))
            }
        } footer: {
            Spacer()
            Button(L("Done")) { dismiss() }.capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
        }
    }

    private func note(_ title: String?, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title { Text(title).font(Theme.Font.headline) }
            Text(text).font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func name(_ k: DeviceRegion.Kind) -> String {
        switch k {
        case .timeZone: L("Time zone")
        case .region: L("Region")
        case .language: L("Language")
        }
    }

    private func comparison(_ r: DeviceRegion.Row) -> String {
        r.verdict == .unknown ? L("Mac: \(r.mac)") : L("Mac: \(r.mac) · proxy: \(r.address)")
    }

    private func verdict(_ v: DeviceRegion.Verdict) -> String {
        switch v {
        case .same: L("Matches")
        case .differs: L("Does not match")
        case .unknown: L("Unknown")
        }
    }

    private func color(_ v: DeviceRegion.Verdict) -> Color {
        switch v {
        case .same: Theme.green
        case .differs: Theme.orange
        case .unknown: Theme.labelSecondary
        }
    }

    private func howTo(_ k: DeviceRegion.Kind) -> String {
        switch k {
        case .timeZone: L("System Settings → General → Date & Time: turn off the automatic time zone and choose a city in the proxy’s country. The clock in the menu bar then shows that country’s time.")
        case .region: L("System Settings → General → Language & Region → Region: choose the proxy’s country. Date and currency formats change too.")
        case .language: L("System Settings → General → Language & Region → Preferred Languages: put the language of the proxy’s country first. The whole Mac switches to it, so decide whether you need this. Then restart the browser.")
        }
    }
}
