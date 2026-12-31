import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct SupportTests {
    let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Sources/BubbleZip/Resources/Support").standardized

    func config() throws -> SupportConfig {
        try JSONDecoder().decode(SupportConfig.self, from: Data(contentsOf: resources.appendingPathComponent("support.json")))
    }

    /// The code as the window draws it: on the light card, the middle left
    /// empty and covered by a dark disc (the worst an icon can do).
    func picture(_ grid: [[Bool]], module m: Int = 6) -> CGImage {
        let n = grid.count, side = (n + 8) * m
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1))
        for y in 0..<n {
            for x in 0..<n where grid[y][x] && !SupportQR.isUnderLogo(x, y, n) {
                ctx.fill(CGRect(x: (x + 4) * m, y: side - (y + 5) * m, width: m, height: m))
            }
        }
        let d = Double(side - 8 * m) * SupportQR.logoShare
        ctx.fillEllipse(in: CGRect(x: (Double(side) - d) / 2, y: (Double(side) - d) / 2, width: d, height: d))
        return ctx.makeImage()!
    }

    func decode(_ image: CGImage) -> String? {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)?.messageString
    }

    @Test func namesFollowTheRule() {
        func c(_ s: String, _ n: String) -> String { SupportConfig.Currency(symbol: s, network: n, address: "").title }
        #expect(c("USDT", "tron") == "USDT(TRC-20)")
        #expect(c("BTC", "bitcoin") == "BTC")
        #expect(c("ETH", "arbitrum") == "ETH(Arbitrum)")
    }

    @Test(arguments: [1, 2, 5, 7, 10, 14, 15]) func encoderReadsBackAtEverySize(version: Int) throws {
        let text = String(repeating: "Ab9/", count: 40).prefix(version == 1 ? 6 : version * 7)
        let grid = try #require(SupportQR.grid(String(text), version: version))
        #expect(grid.count == version * 4 + 17)
        #expect(decode(picture(grid)) == String(text))
    }

    @Test func everyCodeInTheFileReadsBack() throws {
        let config = try config()
        #expect(!config.currencies.isEmpty)
        for currency in config.currencies {
            #expect(SupportConfig.networks[currency.network] != nil)
            #expect(FileManager.default.fileExists(atPath: resources.appendingPathComponent("coin-\(currency.symbol.lowercased()).svg").path))
            #expect(currency.payload(amountUSD: nil) == currency.address)
            let version = try #require(SupportQR.version(for: currency, amounts: config.amountsUSD))
            let amounts: [Int?] = (currency.amountURI == nil ? [] : config.amountsUSD.map { $0 }) + [nil]
            for amount in amounts {
                let text = try #require(currency.payload(amountUSD: amount))
                if let amount { #expect(text.contains("amount=\(amount)") && text.contains(currency.address)) }
                let grid = try #require(SupportQR.grid(text, version: version))
                #expect(decode(picture(grid, module: 4)) == text)
            }
        }
    }

    @Test func contactLinks() throws {
        let c = SupportContact(telegramBot: "example_bot", email: "a.b@example.com")
        let chat = try #require(c.telegramURL(app: "2.8.0", system: "27.3.0")).absoluteString
        #expect(chat == "https://t.me/example_bot?start=mac_2-8-0_27-3-0")
        #expect(c.telegramURL(app: "2.8 beta", system: "27")?.absoluteString == "https://t.me/example_bot")
        #expect(c.mailURL(subject: "Да & нет?", body: "1+1\n2")?.absoluteString
            == "mailto:a.b@example.com?subject=%D0%94%D0%B0%20%26%20%D0%BD%D0%B5%D1%82%3F&body=1%2B1%0D%0A2")
        #expect(decode(picture(try #require(SupportQR.grid(chat)), module: 4)) == chat)
    }

    @Test func emptyOrStrangeContactsAreHidden() throws {
        #expect(SupportContact(telegramBot: "", email: "").isEmpty)
        #expect(SupportContact(telegramBot: "bot?x=1", email: "a@b?bcc=c@d.e").isEmpty)
        let file = try JSONDecoder().decode(SupportContact.self, from: Data(contentsOf: resources.appendingPathComponent("contact.json")))
        #expect(file.telegramBot.isEmpty || file.hasTelegram)
        #expect(file.email.isEmpty || file.hasEmail)
    }
}
