import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct LocalizationTests {
    @Test func fillsValuesInOrderAndByNumber() {
        #expect(LText.fill("Mac: %@ · proxy: %@", ["A", "B"]) == "Mac: A · proxy: B")
        #expect(LText.fill("%2$@ из %1$@", ["A", "B"]) == "B из A")
        #expect(LText.fill("100% ready: %@", ["%@"]) == "100% ready: %@")
        #expect(LText.fill("plain", []) == "plain")
    }

    @Test func readsTheValuesOfHelperMessages() {
        #expect(HelperText.values(of: "Not allowed: /tmp/x", in: "Not allowed: %@") == ["/tmp/x"])
        #expect(HelperText.values(of: "pfctl -f failed: line 3", in: "%@ %@ failed: %@") == ["pfctl", "-f", "line 3"])
        #expect(HelperText.values(of: "Something else", in: "Not allowed: %@") == nil)
        #expect(HelperText.localized("A text nobody knows") == "A text nobody knows")
    }

    /// Every text has the same number of inserted values in both languages.
    @Test func translationsKeepTheValues() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/BubbleZip/Localization/ru.lproj/Localizable.strings").standardizedFileURL
        let table = try #require(NSDictionary(contentsOf: file) as? [String: String])
        #expect(table.count > 600)
        func count(_ s: String) -> Int {
            s.components(separatedBy: "%@").count - 1 + (1...9).filter { s.contains("%\($0)$@") }.count
        }
        var broken: [String] = []
        for (en, ru) in table where count(en) != count(ru) { broken.append(en) }
        #expect(broken.isEmpty, "\(broken)")
    }

    @Test func tailscaleRange() {
        #expect(CompatibilityParsers.isTailscaleRange("100.64.0.1"))
        #expect(CompatibilityParsers.isTailscaleRange("100.127.255.254"))
        #expect(!CompatibilityParsers.isTailscaleRange("100.128.0.1"))
        #expect(!CompatibilityParsers.isTailscaleRange("100.63.0.1"))
        #expect(!CompatibilityParsers.isTailscaleRange("10.64.0.1"))
        #expect(!CompatibilityParsers.isTailscaleRange("100.64.0"))
    }

    @Test func noRequestGoesPastARunningTunnel() {
        #expect(!TunnelSession.ports(serviceRunning: true).contains(nil))
    }
}
