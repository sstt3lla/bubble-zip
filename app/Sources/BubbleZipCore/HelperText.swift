import Foundation

/// The root helper always answers in English; the app shows its messages in the chosen language.
enum HelperText {
    /// The texts of HelperError.step with inserted values; scripts/app/l10n-keys.py checks the list.
    private static let patterns = [
        "%@ %@ failed: %@",
        "cannot write %@",
        "cannot write %@ (%@)",
        "rule database %@ is missing or has a bad name",
        "Xray rejected the XHTTP servers: %@",
        "sing-box rejected the config: %@",
        "Cannot read %@",
        "%@ was changed after the installation. Install Bubble Zip again.",
        "Not allowed: %@",
        "%@ is not a sing-box service",
        "sing-box path is not allowed: %@",
        "The log could not be cleared (%@)",
    ]

    static func localized(_ message: String) -> String {
        let exact = LKey(message)
        if exact != message { return exact }
        // The most exact pattern first: "%@ %@ failed: %@" would fit almost anything.
        for p in patterns.sorted(by: { fixed($0) > fixed($1) }) {
            if let v = values(of: message, in: p) { return LText.fill(LKey(p), v) }
        }
        return message
    }

    private static func fixed(_ p: String) -> Int { p.replacingOccurrences(of: "%@", with: "").count }

    /// The values that turn the pattern into the message, or nil.
    static func values(of message: String, in pattern: String) -> [String]? {
        let parts = pattern.components(separatedBy: "%@")
        guard let first = parts.first, let last = parts.last, parts.count > 1, message.hasPrefix(first) else { return nil }
        var rest = message.dropFirst(first.count), out: [String] = []
        for part in parts.dropFirst().dropLast() {
            guard let r = rest.range(of: part) else { return nil }
            out.append(String(rest[..<r.lowerBound]))
            rest = rest[r.upperBound...]
        }
        guard rest.hasSuffix(last) else { return nil }
        out.append(String(rest.dropLast(last.count)))
        return out
    }
}
