import Foundation

/// What apps and sites can read from the Mac itself: time zone, region and
/// language. A proxy does not change them, so they are compared with the country
/// of its address. Nothing here asks the network or changes a setting.
public struct DeviceRegion: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case timeZone, region, language }
    public enum Verdict: Sendable { case same, differs, unknown }

    public struct Row: Identifiable, Hashable, Sendable {
        public var kind: Kind
        public var mac: String
        public var address: String
        public var verdict: Verdict
        public var id: Kind { kind }
    }

    public var zone: TimeZone
    public var region: String?
    public var language: String?

    public init(zone: TimeZone, region: String?, language: String?) {
        self.zone = zone; self.region = region; self.language = language
    }

    /// The Mac's own settings. The language list is read from the global domain:
    /// the app overrides it for itself when its language is changed.
    public static var current: DeviceRegion {
        NSTimeZone.resetSystemTimeZone()
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        let first = (global?["AppleLanguages"] as? [String])?.first
        let locale = (global?["AppleLocale"] as? String).map(Locale.init(identifier:)) ?? .current
        return DeviceRegion(zone: .current, region: locale.region?.identifier,
                            language: first.flatMap { Locale(identifier: $0).language.languageCode?.identifier })
    }

    /// Compare with the address. Zones count as equal when their clocks agree.
    public func rows(country: String?, timezone: String?, now: Date = Date()) -> [Row] {
        let there = timezone.flatMap(TimeZone.init(identifier:))
        let expected = country.map(Self.languages(in:)) ?? []
        return [
            Row(kind: .timeZone, mac: Self.zoneName(zone, now: now),
                address: there.map { Self.zoneName($0, now: now) } ?? L("unknown"),
                verdict: there.map { Self.sameClock(zone, $0, now: now) ? .same : .differs } ?? .unknown),
            Row(kind: .region, mac: region.map(Self.countryName) ?? L("unknown"),
                address: country.map(Self.countryName) ?? L("unknown"),
                verdict: region == nil || country == nil ? .unknown : (region == country?.uppercased() ? .same : .differs)),
            Row(kind: .language, mac: language.map(Self.languageName) ?? L("unknown"),
                address: expected.isEmpty ? L("unknown") : expected.prefix(3).map(Self.languageName).joined(separator: ", "),
                verdict: language == nil || expected.isEmpty ? .unknown : (expected.contains(language!) ? .same : .differs)),
        ]
    }

    /// Same offset now and in half a year, so summer time is taken into account.
    public static func sameClock(_ a: TimeZone, _ b: TimeZone, now: Date = Date()) -> Bool {
        let later = now.addingTimeInterval(182 * 86_400)
        return a.secondsFromGMT(for: now) == b.secondsFromGMT(for: now)
            && a.secondsFromGMT(for: later) == b.secondsFromGMT(for: later)
    }

    public static func countryName(_ code: String) -> String {
        Localizer.language.locale.localizedString(forRegionCode: code.uppercased()) ?? code
    }

    public static func languageName(_ code: String) -> String {
        Localizer.language.locale.localizedString(forLanguageCode: code) ?? code
    }

    /// `Europe/Berlin (GMT+1)`
    public static func zoneName(_ zone: TimeZone, now: Date = Date()) -> String {
        let s = zone.secondsFromGMT(for: now), h = abs(s) / 3600, m = abs(s) % 3600 / 60
        return "\(zone.identifier) (GMT\(s < 0 ? "−" : "+")\(h)\(m == 0 ? "" : String(format: ":%02d", m)))"
    }

    /// Languages with that country among the locales macOS knows.
    static func languages(in country: String) -> [String] {
        let code = country.uppercased()
        // The main language comes from the system's likely-subtags data.
        let main = Locale.Language(identifier: "und-\(code)").maximalIdentifier.split(separator: "-").first.map(String.init)
        return main.map { [$0] } ?? []
    }
}
