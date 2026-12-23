import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct AppTargetTests {
    let telegram = AppTarget(path: "/Applications/Telegram.app", name: "Telegram")

    private func matches(_ app: AppTarget, _ program: String) -> Bool {
        app.ruleValues.contains { program.range(of: $0, options: .regularExpression) != nil }
    }

    @Test func aRuleCoversEveryProgramInsideTheApp() {
        #expect(matches(telegram, "/Applications/Telegram.app/Contents/MacOS/Telegram"))
        #expect(matches(telegram, "/Applications/Telegram.app/Contents/Frameworks/X Helper.app/Contents/MacOS/X Helper"))
        #expect(!matches(telegram, "/Applications/Telegram.app.old/Contents/MacOS/Telegram"))
    }

    @Test func safariMatchesTheSystemNetworkProcess() {
        let safari = AppTarget(path: "/Applications/Safari.app", name: "Safari")
        #expect(matches(safari, "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking"))
        #expect(matches(safari, "/System/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari"))
    }

    @Test func dotsInPathsAreNotWildcards() {
        let app = AppTarget(path: "/Applications/A.B (1).app", name: "A.B")
        #expect(matches(app, "/Applications/A.B (1).app/Contents/MacOS/x"))
        #expect(!matches(app, "/Applications/AxB (1).app/Contents/MacOS/x"))
        #expect(AppTarget.displayName(ofValue: app.ruleValues[0]) == "A.B (1)")
    }

    @Test func aLinkBecomesTheNameOfItsSite() {
        #expect(RuleValidation.siteName("https://www.Example.com/a?b") == "example.com")
        #expect(RuleValidation.siteName("example.com:8080") == "example.com")
        #expect(RuleValidation.siteName("hello") == nil)
        #expect(RuleValidation.siteName("10.0.0.1") == nil)
        #expect(RuleValidation.siteName("geosite:openai") == nil)
        #expect(RuleValidation.siteName("пример.рф") == "xn--e1afmkfd.xn--p1ai")
    }

    /// The hidden set of 2.5.0–2.6.2 was checked first wherever it stood.
    @Test func hiddenChoicesBecomeAnOrdinarySetWithTheSameRoutes() throws {
        let secrets = MemorySecretStore()
        var d = try SampleData.make(secrets: secrets)
        let id = UUID(uuidString: "B0BB1E00-0000-4000-8000-000000000001")!
        let choices = RuleSet(id: id, name: "My Choices", rules: [
            Rule(name: "example.com", kind: .website, values: ["example.com"], route: .vpn),
            Rule(name: "Telegram", kind: .app, values: telegram.ruleValues, route: .direct),
        ])
        func config(_ d: AppData) throws -> Data {
            try KitExporter(data: d, secrets: secrets).buildConfig(mode: .mixed, rulesDir: "/r", fileExists: { _ in true }).encoded()
        }
        var first = d
        first.routing.ruleSets.insert(choices, at: 0)
        d.routing.ruleSets.append(choices)
        let others = d.routing.ruleSets.dropLast().map(\.id)
        d.showHiddenChoices()
        #expect(try config(d) == config(first))
        #expect(d.routing.ruleSets[0].rules == choices.rules)
        #expect(d.routing.ruleSets[0].id != id)
        #expect(d.routing.ruleSets.dropFirst().map(\.id) == others)
        // Moved down by the user, it stays there.
        d.routing.ruleSets.append(d.routing.ruleSets.removeFirst())
        let moved = d
        d.showHiddenChoices()
        #expect(d == moved)
    }

    @Test func oldDirectRulesMoveOnce() {
        var d = AppData()
        d.proxies = [ProxyConnection(name: "P", host: "h", port: 1)]
        d.settings.directRulesMovedToProxy = nil
        d.routing.ruleSets = [RuleSet(name: "Old", rules: [Rule(name: "a", kind: .app, values: ["a"], route: .direct)])]
        d.moveDirectRulesToProxy()
        #expect(d.routing.ruleSets[0].rules[0].route == .proxy)
        d.routing.ruleSets[0].rules[0].route = .direct
        d.moveDirectRulesToProxy()
        #expect(d.routing.ruleSets[0].rules[0].route == .direct)
    }
}
