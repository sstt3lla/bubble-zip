import Foundation

/// Where Help → Contact support leads (`Resources/Support/contact.json`, one file for
/// Mac and Windows): a Telegram bot and a mailbox. An empty value hides its button.
/// Only the versions of the app and the system go into the links, nothing about the connections.
public struct SupportContact: Decodable, Equatable, Sendable {
    public var telegramBot: String
    public var email: String

    public init(telegramBot: String, email: String) {
        self.telegramBot = telegramBot
        self.email = email
    }

    public var hasTelegram: Bool { telegramBot.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_]{4,31}/#) != nil }
    public var hasEmail: Bool { email.wholeMatch(of: #/[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/#) != nil }
    public var isEmpty: Bool { !hasTelegram && !hasEmail }

    /// Telegram allows only letters, digits, "_" and "-" in the start value: `mac_2-8-0_27-3-0`.
    public func telegramURL(app: String, system: String) -> URL? {
        guard hasTelegram else { return nil }
        let start = ["mac", app, system].map { $0.replacingOccurrences(of: ".", with: "-") }.joined(separator: "_")
        let safe = start.wholeMatch(of: #/[A-Za-z0-9_-]{1,64}/#) != nil
        return URL(string: "https://t.me/\(telegramBot)" + (safe ? "?start=\(start)" : ""))
    }

    public func mailURL(subject: String, body: String) -> URL? {
        guard hasEmail else { return nil }
        // Only plain characters stay: "&", "+" and "?" would break the letter apart.
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encoded(_ s: String) -> String {
            s.replacingOccurrences(of: "\n", with: "\r\n").addingPercentEncoding(withAllowedCharacters: plain) ?? ""
        }
        return URL(string: "mailto:\(email)?subject=\(encoded(subject))&body=\(encoded(body))")
    }
}
