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
}
