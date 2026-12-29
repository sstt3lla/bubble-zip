import CoreGraphics
import CoreImage
import Foundation

/// What the Support window offers (`Resources/Support/support.json`) and the QR
/// codes it shows. The rules for both are in `app/SUPPORT_QR.md`.
public struct SupportConfig: Decodable, Sendable {
    public struct Currency: Decodable, Hashable, Identifiable, Sendable {
        /// Ticker: "USDT".
        public var symbol: String
        /// Network id, a key of `SupportConfig.networks`: "tron".
        public var network: String
        public var address: String
        /// Payment link with `{address}` and `{amount}`; without it only "Custom" is offered.
        public var amountURI: String?
        /// The wallet that opens `amountURI`.
        public var amountWallet: String?

        public var id: String { "\(symbol)-\(network)".lowercased() }
        public var isNative: Bool { SupportConfig.networks[network]?.native == symbol }
        /// SYMBOL(NETWORK), for example "USDT(TRC-20)"; a coin on its own chain is just "BTC".
        public var title: String {
            isNative ? symbol : "\(symbol)(\(SupportConfig.networks[network]?.label ?? network))"
        }

        /// What the QR code holds. A preset amount is a payment link; no amount
        /// ("Custom") is the bare address, which every wallet reads.
        public func payload(amountUSD: Int?) -> String? {
            guard !address.isEmpty else { return nil }
            guard let amountUSD else { return address }
            guard let amountURI else { return nil }
            return amountURI.replacingOccurrences(of: "{address}", with: address)
                .replacingOccurrences(of: "{amount}", with: String(amountUSD))
        }
    }

    /// Network label used in names, the coin native to it, and its badge icon.
    public static let networks: [String: (label: String, native: String, icon: String)] = [
        "bitcoin": ("Bitcoin", "BTC", "btc"), "ethereum": ("ERC-20", "ETH", "eth"),
        "tron": ("TRC-20", "TRX", "trx"), "bsc": ("BEP-20", "BNB", "bnb"),
        "solana": ("Solana", "SOL", "sol"), "ton": ("TON", "TON", "ton"),
        "polygon": ("Polygon", "POL", "pol"), "arbitrum": ("Arbitrum", "ARB", "arb"),
        "base": ("Base", "", "base"), "litecoin": ("Litecoin", "LTC", "ltc"),
        "dogecoin": ("Dogecoin", "DOGE", "doge"), "xrp": ("XRP Ledger", "XRP", "xrp"),
    ]

    public var title: String
    public var message: String
    public var amountsUSD: [Int]
    public var defaultAmountUSD: Int?
    public var currencies: [Currency]
    /// Payment by card, a page in the browser. No code: it is a link, not an address.
    public var cardURL: URL?

    public init(title: String, message: String, amountsUSD: [Int], defaultAmountUSD: Int?, currencies: [Currency]) {
        self.title = title
        self.message = message
        self.amountsUSD = amountsUSD
        self.defaultAmountUSD = defaultAmountUSD
        self.currencies = currencies
    }
}

public enum SupportQR {
    /// The grid size every code of one currency shares: the one its longest
    /// payload needs.
    public static func version(for currency: SupportConfig.Currency, amounts: [Int]) -> Int? {
        let texts = ([nil] + amounts.map { Int?.some($0) }).compactMap { currency.payload(amountUSD: $0) }
        return texts.map(\.utf8.count).max().flatMap(QREncoder.version(forBytes:))
    }

    public static func grid(_ text: String, version: Int) -> [[Bool]]? { QREncoder.grid(text, version: version) }
    /// The smallest grid that holds the text.
    public static func grid(_ text: String) -> [[Bool]]? {
        QREncoder.version(forBytes: text.utf8.count).flatMap { QREncoder.grid(text, version: $0) }
    }

    /// The corner squares, 7 × 7 each, by their upper left module.
    public static func corners(_ n: Int) -> [(Int, Int)] { [(0, 0), (n - 7, 0), (0, n - 7)] }

    public static func isCorner(_ x: Int, _ y: Int, _ n: Int) -> Bool {
        corners(n).contains { x >= $0.0 && x < $0.0 + 7 && y >= $0.1 && y < $0.1 + 7 }
    }

    /// Share of the side the middle icon takes; no modules are drawn under it.
    public static let logoShare = 0.2

    public static func isUnderLogo(_ x: Int, _ y: Int, _ n: Int) -> Bool {
        let half = Double(n) / 2, dx = Double(x) + 0.5 - half, dy = Double(y) + 0.5 - half
        return (dx * dx + dy * dy).squareRoot() < Double(n) * logoShare / 2 + 0.7
    }
}
