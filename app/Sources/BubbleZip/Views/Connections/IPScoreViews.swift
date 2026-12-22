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
            if checking {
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
        // Older than a day: paler until the next check.
        .opacity(report?.isFresh == false && !checking ? 0.55 : 1)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }

    private var help: String {
        guard let report else { return checking ? L("Checking the address…") : L("The address is not checked yet. Open Connections and press the score.") }
        return L("Address score \(report.score.map(String.init) ?? "—"): \(report.level.title). \(report.summary)")
    }
}

/// The score tag that opens the passport (Connections rows).
struct ScoreTagButton: View {
    let key: String
    let report: IPPassport.Report?
    var checking = false
    var canRecheck = true
    var recheck: (() -> Void)?
    @State private var open = false

    var body: some View {
        Button { open = true } label: { ScoreTag(report: report, checking: checking) }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                IPPassportView(key: key, canRecheck: canRecheck, recheck: recheck)
            }
    }
}

/// What the eight lookups said (ip-passport skill, answer layout). It reads the
/// model itself: a popover does not redraw from values its opener passed in.
struct IPPassportView: View {
    let key: String
    var canRecheck = true
    var recheck: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var showSources = false

    var body: some View {
        let report = model.ipScores[key]
        let checking = model.scoring.contains(key)
        /// Set while the lookups of a new passport are out.
        let answered = model.scoreAnswered[key]
        let error = model.scoreErrors[key]
        VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
            VStack(alignment: .leading, spacing: Theme.Gap.stackXs) {
                HStack(spacing: Theme.Gap.inlineMd) {
                    ScoreTag(report: report, checking: checking)
                    Text(report?.level.title ?? L("Not checked")).font(Theme.Font.headline)
                    Spacer()
                    if let report {
                        Text(verbatim: report.maskedIP).font(Theme.Font.mono).foregroundStyle(Theme.labelSecondary)
                    }
                }
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(verbatim: status(report, checking: checking, answered: answered?.count))
                        .font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                }
            }
            if let error, !checking {
                Text(verbatim: report == nil ? error : L("Last check failed. \(error)"))
                    .font(Theme.Font.callout).foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let answered {
                FormSection {
                    ForEach(Array(IPPassport.Source.allCases.enumerated()), id: \.element) { i, source in
                        if i > 0 { RowDivider() }
                        if let row = answered[source] { rowView(row) }
                        else { FormRow(title: source.title) { ProgressView().controlSize(.small) } }
                    }
                }
            } else if let report {
                Text(report.summary).font(Theme.Font.callout).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Gap.stackMd) {
                        facts(report)
                        findings(report)
                        sites(report)
                        DisclosureGroup(isExpanded: $showSources) {
                            FormSection {
                                ForEach(Array(report.rows.enumerated()), id: \.offset) { i, row in
                                    if i > 0 { RowDivider() }
                                    rowView(row)
                                }
                            }
                        } label: { Text(L("What each service answered")).font(Theme.Font.subheadlineSemibold) }
                    }
                }
                .frame(height: 380)
                Text(L("The score is about the address now, not about your accounts. It is checked again after a day and whenever the address changes."))
                    .font(Theme.Font.subheadline).foregroundStyle(Theme.labelTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if error == nil || checking {
                Text(checking ? L("Checking runs through this connection; it takes a few seconds.")
                     : (canRecheck ? L("Not checked yet. Press Check Again to measure it now.") : L("The score can be measured once Bubble Zip is set up.")))
                    .font(Theme.Font.callout).foregroundStyle(Theme.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if report?.level == .flagged, report?.warningDismissed == false {
                    Button(L("Don’t Warn for This Address")) { model.dismissIPWarning(key) }
                        .buttonStyle(.plain).foregroundStyle(Theme.link).font(Theme.Font.bodyMedium)
                }
                Spacer()
                if let recheck {
                    Button(checking ? L("Checking…") : L("Check Again"), action: recheck).capsuleButton()
                        .disabled(checking || !canRecheck)
                }
            }
        }
        .padding(Theme.Pad.sheetX)
        .frame(width: 440)
    }

    private func status(_ report: IPPassport.Report?, checking: Bool, answered: Int?) -> String {
        if checking {
            guard let answered, answered > 0 else { return L("Checking the exit address…") }
            return L("Checking · \(answered) of \(IPPassport.Source.allCases.count) answered")
        }
        guard let report else { return L("Never checked") }
        let when = ConnectionsView.relative(report.date)
        var text = report.isFresh ? L("Checked \(when)") : L("Outdated · checked \(when)")
        if let c = report.confirmed, c.timeIntervalSince(report.date) > 60 {
            text += L(" · same address \(ConnectionsView.relative(c))")
        }
        return text
    }

    private func row(_ title: String, _ value: String, color: Color = Theme.labelSecondary) -> some View {
        FormRow(title: title) {
            Text(verbatim: value).font(Theme.Font.subheadline).foregroundStyle(color)
                .lineLimit(2).multilineTextAlignment(.trailing)
        }
    }

    /// Where the address is, whose it is, and whether the Mac's clock agrees.
    @ViewBuilder private func facts(_ r: IPPassport.Report) -> some View {
        let place = [r.country.map(DeviceRegion.countryName), r.city].compactMap { $0 }.joined(separator: ", ")
        FormSection {
            row(L("Location"), place.isEmpty ? L("Could Not Check") : place)
            RowDivider()
            row(L("Provider"), r.provider ?? L("Could Not Check"))
            RowDivider()
            row(L("Address Type"), addressType(r))
            RowDivider()
            if let zone = r.timezone.flatMap(TimeZone.init(identifier:)) {
                let same = zone.secondsFromGMT() == TimeZone.current.secondsFromGMT()
                row(L("Mac Time Zone"), same ? L("Matches the address") : L("Differs: \(DeviceRegion.zoneName(.current)), the address is in \(DeviceRegion.zoneName(zone))"),
                    color: same ? Theme.labelSecondary : Theme.orange)
            } else { row(L("Mac Time Zone"), L("Could Not Check")) }
        }
    }

    private func addressType(_ r: IPPassport.Report) -> String {
        let kinds = Set(r.findings.map(\.kind))
        if kinds.contains(.hosting) || kinds.contains(.hostingExpected) { return L("Server (data centre)") }
        if kinds.contains(.mobile) { return L("Mobile") }
        if kinds.contains(.home) { return L("Looks like a home one") }
        return L("Could Not Check")
    }

    /// Every lost point with its reason.
    @ViewBuilder private func findings(_ r: IPPassport.Report) -> some View {
        if !r.findings.isEmpty {
            FormSection(title: L("Why This Score")) {
                ForEach(Array(r.findings.enumerated()), id: \.offset) { i, f in
                    if i > 0 { RowDivider() }
                    HStack(alignment: .top, spacing: Theme.Gap.inlineMd) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: f.title).font(Theme.Font.bodyMedium)
                            Text(verbatim: f.meaning).font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Text(verbatim: f.cost > 0 ? "−\(f.cost)" : "✓")
                            .font(Theme.Font.bodyMedium).monospacedDigit()
                            .foregroundStyle(f.cost >= 26 ? Theme.red : (f.cost > 0 ? Theme.orange : Theme.green))
                    }
                    .padding(.horizontal, Theme.Pad.rowX)
                    .padding(.vertical, Theme.Pad.rowYTwoLine)
                }
            }
        }
    }

    @ViewBuilder private func sites(_ r: IPPassport.Report) -> some View {
        if !r.sites.isEmpty {
            FormSection(title: L("Do Sites Open")) {
                ForEach(Array(r.sites.enumerated()), id: \.offset) { i, s in
                    if i > 0 { RowDivider() }
                    if let ms = s.ms, let code = s.httpError {
                        row(s.name, L("answers in \(ms) ms, but refused this check (\(code)). Try it in a browser"), color: Theme.orange)
                    } else if let ms = s.ms {
                        row(s.name, L("opens, \(ms) ms"), color: ms > 3000 ? Theme.orange : Theme.green)
                    } else {
                        row(s.name, L("did not answer"), color: Theme.red)
                    }
                }
            }
        }
    }

    private func rowView(_ row: IPPassport.Row) -> some View {
        let value: String
        if let why = row.skipped {
            value = L("could not check: \(LKey(why))")
        } else {
            value = [[row.country, row.city].compactMap { $0 }.joined(separator: ", "),
                     row.asn.map { "AS\($0)" }, row.networkType, row.flags.isEmpty ? nil : row.flags.joined(separator: ", ")]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return FormRow(title: row.source.title) {
            Text(verbatim: value.isEmpty ? "—" : value)
                .font(Theme.Font.subheadline)
                .foregroundStyle(row.skipped != nil ? Theme.labelTertiary : (row.flags.contains { $0 != "Anycast" } ? Theme.red : Theme.labelSecondary))
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
    }
}
