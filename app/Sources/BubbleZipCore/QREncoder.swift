/// A small QR encoder: byte mode, error correction H, versions 1–15.
///
/// The system generator picks the size by the text length, so two amounts and
/// the bare address come out on different grids and nothing can stay in place
/// when one code turns into another. Here the size and the mask are fixed by
/// the caller, so codes of one window share their grid.
enum QREncoder {
    private static let eccPerBlock = [17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24]
    private static let blockCount = [1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18]
    static let versions = 1...15

    private static func rawCodewords(_ v: Int) -> Int {
        var bits = (16 * v + 128) * v + 64
        if v >= 2 {
            let n = v / 7 + 2
            bits -= (25 * n - 10) * n - 55
            if v >= 7 { bits -= 36 }
        }
        return bits / 8
    }

    private static func dataCodewords(_ v: Int) -> Int { rawCodewords(v) - eccPerBlock[v - 1] * blockCount[v - 1] }

    /// The smallest version that holds `bytes` bytes.
    static func version(forBytes bytes: Int) -> Int? {
        versions.first { bytes * 8 + 4 + ($0 < 10 ? 8 : 16) <= dataCodewords($0) * 8 }
    }

    // MARK: Reed–Solomon over GF(256), polynomial 0x11D

    private static func multiply(_ x: UInt8, _ y: UInt8) -> UInt8 {
        var z = 0
        for i in stride(from: 7, through: 0, by: -1) {
            z = (z << 1) ^ ((z >> 7) * 0x11D)
            z ^= (Int(y >> i) & 1) * Int(x)
        }
        return UInt8(z & 0xFF)
    }

    private static func remainder(_ data: [UInt8], degree: Int) -> [UInt8] {
        var divisor = [UInt8](repeating: 0, count: degree)
        divisor[degree - 1] = 1
        var root: UInt8 = 1
        for _ in 0..<degree {
            for j in 0..<degree {
                divisor[j] = multiply(divisor[j], root)
                if j + 1 < degree { divisor[j] ^= divisor[j + 1] }
            }
            root = multiply(root, 2)
        }
        var result = [UInt8](repeating: 0, count: degree)
        for byte in data {
            let factor = byte ^ result.removeFirst()
            result.append(0)
            for i in 0..<degree { result[i] ^= multiply(divisor[i], factor) }
        }
        return result
    }

    private static func codewords(_ text: [UInt8], _ v: Int) -> [UInt8] {
        var bits: [Bool] = []
        func append(_ value: Int, _ length: Int) {
            for i in stride(from: length - 1, through: 0, by: -1) { bits.append((value >> i) & 1 == 1) }
        }
        let capacity = dataCodewords(v)
        append(4, 4)
        append(text.count, v < 10 ? 8 : 16)
        text.forEach { append(Int($0), 8) }
        append(0, min(4, capacity * 8 - bits.count))
        append(0, (8 - bits.count % 8) % 8)
        var pad = 0xEC
        while bits.count < capacity * 8 { append(pad, 8); pad ^= 0xEC ^ 0x11 }
        let data = stride(from: 0, to: bits.count, by: 8).map { i in
            UInt8(bits[i..<i + 8].reduce(0) { $0 << 1 | ($1 ? 1 : 0) })
        }

        // Split into blocks (the last ones are one byte longer), add the
        // correction bytes and interleave.
        let blocks = blockCount[v - 1], ecc = eccPerBlock[v - 1], raw = rawCodewords(v)
        let short = blocks - raw % blocks, shortData = raw / blocks - ecc
        var offset = 0, parts: [[UInt8]] = [], checks: [[UInt8]] = []
        for b in 0..<blocks {
            let length = shortData + (b < short ? 0 : 1)
            let part = Array(data[offset..<offset + length])
            offset += length
            parts.append(part)
            checks.append(remainder(part, degree: ecc))
        }
        var out: [UInt8] = []
        for i in 0...shortData { for p in parts where i < p.count { out.append(p[i]) } }
        for i in 0..<ecc { for c in checks { out.append(c[i]) } }
        return out
    }

    /// Dark squares, row 0 at the top, without a quiet zone.
    static func grid(_ text: String, version v: Int) -> [[Bool]]? {
        let bytes = Array(text.utf8)
        guard versions.contains(v), let smallest = version(forBytes: bytes.count), v >= smallest else { return nil }
        let n = v * 4 + 17
        var dark = [[Bool]](repeating: [Bool](repeating: false, count: n), count: n)
        var fixed = dark
        func set(_ x: Int, _ y: Int, _ on: Bool) {
            guard x >= 0, y >= 0, x < n, y < n else { return }
            dark[y][x] = on
            fixed[y][x] = true
        }
        for i in 0..<n { set(6, i, i % 2 == 0); set(i, 6, i % 2 == 0) }
        for (cx, cy) in [(3, 3), (n - 4, 3), (3, n - 4)] {
            for dy in -4...4 { for dx in -4...4 {
                let d = max(abs(dx), abs(dy))
                set(cx + dx, cy + dy, d != 2 && d != 4)
            } }
        }
        if v >= 2 {
            let count = v / 7 + 2
            let step = (v * 4 + count * 2 + 1) / (count * 2 - 2) * 2
            var places = [6]
            for i in 0..<count - 1 { places.insert(n - 7 - i * step, at: 1) }
            for (i, x) in places.enumerated() {
                for (j, y) in places.enumerated()
                where !(i == 0 && j == 0) && !(i == 0 && j == count - 1) && !(i == count - 1 && j == 0) {
                    for dy in -2...2 { for dx in -2...2 { set(x + dx, y + dy, max(abs(dx), abs(dy)) != 1) } }
                }
            }
        }
        // Format: level H and mask 0.
        let format = 2 << 3
        var rem = format
        for _ in 0..<10 { rem = (rem << 1) ^ ((rem >> 9) * 0x537) }
        let f = (format << 10 | rem) ^ 0x5412
        func bit(_ value: Int, _ i: Int) -> Bool { (value >> i) & 1 == 1 }
        for i in 0...5 { set(8, i, bit(f, i)) }
        set(8, 7, bit(f, 6)); set(8, 8, bit(f, 7)); set(7, 8, bit(f, 8))
        for i in 9..<15 { set(14 - i, 8, bit(f, i)) }
        for i in 0..<8 { set(n - 1 - i, 8, bit(f, i)) }
        for i in 8..<15 { set(8, n - 15 + i, bit(f, i)) }
        set(8, n - 8, true)
        if v >= 7 {
            var r = v
            for _ in 0..<12 { r = (r << 1) ^ ((r >> 11) * 0x1F25) }
            let info = v << 12 | r
            for i in 0..<18 {
                let a = n - 11 + i % 3, b = i / 3
                set(a, b, bit(info, i)); set(b, a, bit(info, i))
            }
        }
        // Data in two-column zigzags from the lower right, mask 0 applied.
        let data = codewords(bytes, v)
        var i = 0, right = n - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            for step in 0..<n {
                for j in 0..<2 {
                    let x = right - j
                    let y = (right + 1) & 2 == 0 ? n - 1 - step : step
                    guard !fixed[y][x] else { continue }
                    let on = i < data.count * 8 && (data[i >> 3] >> (7 - i & 7)) & 1 == 1
                    dark[y][x] = on != ((x + y) % 2 == 0)
                    i += 1
                }
            }
            right -= 2
        }
        return dark
    }
}
