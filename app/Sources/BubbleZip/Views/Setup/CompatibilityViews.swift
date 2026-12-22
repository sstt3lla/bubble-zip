import SwiftUI
import BubbleZipCore

/// The findings of the compatibility check with a checkbox per fix.
/// Used by Setup Assistant (step "Check This Mac") and by the sheet behind
/// the Home issues. Nothing changes until the user applies the ticked fixes.
struct CompatibilityList: View {
    let findings: [CompatibilityFinding]
    @Binding var ticked: Set<String>

    var body: some View {
        FormSection {
            if findings.isEmpty {
                FormRow(title: L("Nothing will get in the way"), subtitle: L("No other VPN, proxy or sing-box was found"),
                        icon: "filled/circle-check", tint: Theme.green)
            }
            ForEach(Array(findings.enumerated()), id: \.element.id) { i, f in
                if i > 0 { RowDivider(iconInset: true) }
                row(f)
            }
        }
    }

    private func row(_ f: CompatibilityFinding) -> some View {
        let (icon, tint): (String, Color) = switch f.severity {
        case .blocker: ("filled/alert-circle", Theme.red)
        case .fixable: ("filled/alert-triangle", Theme.orange)
        case .info: ("filled/info-circle", Theme.blue)
        }
        return HStack(alignment: .top, spacing: Theme.Gap.inlineLg) {
            IconTile(icon: icon, tint: tint)
            VStack(alignment: .leading, spacing: Theme.Gap.stackXxs) {
                Text(f.title).font(Theme.Font.body).foregroundStyle(Theme.labelPrimary)
                Text(f.message).font(Theme.Font.subheadline).foregroundStyle(Theme.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let fix = f.fixTitle {
                    Toggle(isOn: Binding(get: { ticked.contains(f.id) },
                                         set: { if $0 { ticked.insert(f.id) } else { ticked.remove(f.id) } })) {
                        Text(fix + (f.revertedOnUninstall ? L(" · undone if you uninstall Bubble Zip") : ""))
                            .font(Theme.Font.callout)
                    }
                    .toggleStyle(.checkbox)
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Pad.rowX)
        .padding(.vertical, Theme.Pad.rowYTwoLine)
    }

    /// By default every fix is ticked.
    static func defaultTicks(_ findings: [CompatibilityFinding]) -> Set<String> {
        Set(findings.filter { $0.fixTitle != nil }.map(\.id))
    }
}

/// From the Home issue "Review…".
struct CompatibilitySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var ticked: Set<String> = []
    @State private var errors: [String] = []
    @State private var working = false

    var body: some View {
        SheetScaffold(title: L("Things that get in the way"),
                      message: L("Found on this Mac. Tick what Bubble Zip should fix; nothing changes until you press Fix.")) {
            ScrollView {
                VStack(spacing: Theme.Gap.stackMd) {
                    CompatibilityList(findings: model.compatibility, ticked: $ticked)
                    ForEach(errors, id: \.self) { Text($0).font(Theme.Font.callout).foregroundStyle(Theme.red) }
                }
            }
            .frame(maxHeight: 380)
        } footer: {
            Button(L("Check Again")) { Task { await model.checkCompatibility(); ticked = CompatibilityList.defaultTicks(model.compatibility) } }
                .buttonStyle(.plain).foregroundStyle(Theme.link).font(Theme.Font.bodyMedium)
            Spacer()
            Button(L("Close")) { dismiss() }.capsuleButton().keyboardShortcut(.cancelAction)
            Button {
                Task {
                    working = true
                    errors = await model.applyFixes(model.compatibility.filter { ticked.contains($0.id) })
                    working = false
                    ticked = CompatibilityList.defaultTicks(model.compatibility)
                    if errors.isEmpty && model.compatibilityBlockers.isEmpty { await model.applyNow(startIfStopped: true); dismiss() }
                }
            } label: {
                if working { ProgressView().controlSize(.small) } else { Text(L("Fix")) }
            }
            .capsuleButton(prominent: true).keyboardShortcut(.defaultAction)
            .disabled(ticked.isEmpty || working)
        }
        .onAppear { ticked = CompatibilityList.defaultTicks(model.compatibility) }
    }
}
