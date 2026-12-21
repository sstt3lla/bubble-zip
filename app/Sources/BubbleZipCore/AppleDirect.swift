import Foundation

/// Apple's own system services go to Apple's servers without the proxy, so macOS
/// updates, push and iCloud are fast. Both conditions must hold: the program is on
/// the list AND the address belongs to Apple. A name alone can be faked by any
/// program, and `nsurlsessiond` downloads for every program, not only for Apple.
/// Browsers, WebKit and curl must never be added here.
///
/// The address is read from the connection itself. A program can ask
/// `nsurlsessiond` for `http://its-server/` with a forged `Host: apple.com`, or set
/// its own HTTP proxy there, so that service is trusted only on TLS, where the name
/// comes from the real address.
public enum AppleDirect {
    public static let services = [
        "/System/Library/CoreServices/Software Update.app/Contents/Resources/softwareupdated",
        "/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated",
        "/usr/libexec/mobileassetd",
        "/usr/libexec/trustd",
        "/usr/libexec/sharingd",
        "/System/Library/PrivateFrameworks/ApplePushService.framework/apsd",
        "/System/Library/PrivateFrameworks/CloudKitDaemon.framework/Support/cloudd",
        "/System/Library/PrivateFrameworks/AppStoreDaemon.framework/Support/appstoreagent",
        "/System/Library/PrivateFrameworks/iTunesCloud.framework/Support/itunescloudd",
    ]

    /// Downloads files for every program on the Mac.
    public static let sharedDownloader = "/usr/libexec/nsurlsessiond"

    public static let domains = [
        "apple.com", "cdn-apple.com", "mzstatic.com", "icloud.com", "icloud-content.com",
        "apple-cloudkit.com", "itunes.com", "aaplimg.com",
    ]

    /// iCloud Private Relay carries traffic of Safari and other programs, so it
    /// must stay in the proxy even though the addresses are Apple's.
    public static let relayDomains = [
        "mask.icloud.com", "mask-h2.icloud.com", "mask-api.icloud.com",
        "apple-relay.apple.com", "apple-native-relay.apple.com",
    ]

    /// Relay first: the first rule that matches wins.
    static func rules(defaultOutbound: String) -> [JSONValue] {
        [
            ["enabled": true, "comment": "Private Relay stays protected", "outbound": .string(defaultOutbound),
             "domain_suffix": .array(relayDomains.map(JSONValue.string))],
            ["enabled": true, "comment": "Apple system services", "outbound": "direct",
             "process_path": .array(services.map(JSONValue.string)),
             "domain_suffix": .array(domains.map(JSONValue.string))],
            ["enabled": true, "comment": "Apple downloads", "outbound": "direct",
             "process_path": [.string(sharedDownloader)], "protocol": "tls",
             "domain_suffix": .array(domains.map(JSONValue.string))],
        ]
    }
}
