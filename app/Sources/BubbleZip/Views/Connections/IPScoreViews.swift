import SwiftUI
import BubbleZipCore

extension IPPassport.Level {
    /// clean green · good blue · borderline yellow · flagged red · not checked gray.
    var color: Color {
        switch self {
        case .clean: Theme.green
        case .good: Theme.blue
        case .borderline: Theme.yellow
        case .flagged: Theme.red
        case .unknown: Theme.gray
        }
    }
}

/// IP score tag: a trophy and the score, tinted by the verdict
/// (component `ScoreTag`, built like RouteTag).
struct ScoreTag: View {
    let report: IPPassport.Report?
    var checking = false

    var body: some View {
        let level = report?.level ?? .unknown
        HStack(spacing: Theme.Gap.inlineXs) {
            if checking && report == nil {
                ProgressView().controlSize(.mini).frame(width: 10, height: 10)
            } else {
                Icon("filled/trophy", size: 10).foregroundStyle(level.color)
            }
            Text(verbatim: report?.score.map(String.init) ?? "—")
                .font(Theme.Font.subheadlineSemibold)
                .monospacedDigit()
                .foregroundStyle(Theme.labelPrimary)
        }
        .padding(.horizontal, Theme.Pad.tagX)
        .padding(.vertical, Theme.Pad.tagY)
        .background(level.color.opacity(level == .unknown ? 0.12 : 0.16), in: Capsule())
        .fixedSize()
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }

    private var help: String {
        guard let report else { return checking ? "Checking the IP score…" : "IP score: not checked yet. Open Connections and press the score to measure it." }
        return "IP score \(report.score.map(String.init) ?? "—"): \(report.level.title). \(report.summary)"
    }
}

/// The score tag that opens the passport (Connections rows).
struct ScoreTagButton: View {
    let key: String
    let report: IPPassport.Report?
    var checking = false
    var recheck: (() -> Void)?
    @State private var open = false

    var body: some View {
        Button { open = true } label: { ScoreTag(report: report, checking: checking) }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                IPPassportView(key: key, report: report, checking: checking, recheck: recheck)
            }
    }
}

/// What the eight lookups said (ip-passport skill, answer layout).
struct IPPassportView: View {
    let key: String
    let report: IPPassport.Report?
    var checking: Bool
    var recheck: (() -> Void)?
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
            HStack(spacing: Theme.Gap.inlineMd) {
                ScoreTag(report: report, checking: checking)
                Text(report?.level.title ?? "Not checked").font(Theme.Font.headline)
                Spacer()
                if let report {
                    Text(verbatim: report.maskedIP).font(Theme.Font.mono).foregroundStyle(Theme.labelSecondary)
                }
            }
            if let report {
                Text(report.summary).font(Theme.Font.callout).fixedSize(horizontal: false, vertical: true)
                FormSection {
                    ForEach(Array(report.rows.enumerated()), id: \.offset) { i, row in
                        if i > 0 { RowDivider() }
                        rowView(row)
                    }
                }
                if !report.notes.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Gap.stackXs) {
                        ForEach(report.notes, id: \.self) { n in
                            Text("• \(n)").font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Text("Checked \(ConnectionsView.relative(report.date)). The score is about the address now, not about your accounts. It is checked again after a day and whenever the address changes.")
                    .font(Theme.Font.subheadline).foregroundStyle(Theme.labelTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.scoreErrors[key] ?? (checking
                     ? "Checking runs through this connection; it takes a few seconds."
                     : (model.canCheckIPScore ? "Not checked yet. Press Check Again to measure it now." : "The score can be measured once Bubble Zip is set up.")))
                    .font(Theme.Font.callout).foregroundStyle(model.scoreErrors[key] == nil ? Theme.labelSecondary : Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if report?.level == .flagged, report?.warningDismissed == false {
                    Button("Don’t Warn for This Address") { model.dismissIPWarning(key) }
                        .buttonStyle(.plain).foregroundStyle(Theme.link).font(Theme.Font.bodyMedium)
                }
                Spacer()
                if let recheck {
                    Button("Check Again", action: recheck).capsuleButton()
                        .disabled(checking || !model.canCheckIPScore)
                }
            }
        }
        .padding(Theme.Pad.sheetX)
        .frame(width: 400)
    }

    private func rowView(_ row: IPPassport.Row) -> some View {
        let value: String
        if let why = row.skipped {
            value = "skipped · \(why)"
        } else {
            value = [[row.country, row.city].compactMap { $0 }.joined(separator: ", "),
                     row.asn.map { "AS\($0)" }, row.networkType, row.flags.isEmpty ? nil : row.flags.joined(separator: ", ")]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return FormRow(title: row.source.title) {
            Text(verbatim: value.isEmpty ? "—" : value)
                .font(Theme.Font.subheadline)
                .foregroundStyle(row.skipped != nil ? Theme.labelTertiary : (row.flags.contains { $0 == "proxy" || $0 == "hosting" || $0 == "blacklisted" } ? Theme.red : Theme.labelSecondary))
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
    }
}
