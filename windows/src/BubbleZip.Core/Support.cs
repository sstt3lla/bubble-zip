using System.Text.Json;

namespace BubbleZip.Core;

/// <summary>What the Support window offers (`support.json`, one file for Mac and Windows) and the QR
/// codes it shows. The rules for both are in `app/SUPPORT_QR.md`.</summary>
public sealed record SupportConfig(string Title, string Message, int[] AmountsUSD, int? DefaultAmountUSD, SupportCurrency[] Currencies, string? CardURL = null)
{
    static readonly JsonSerializerOptions Options = new() { PropertyNameCaseInsensitive = true };
    public static SupportConfig Parse(string json) => JsonSerializer.Deserialize<SupportConfig>(json, Options)!;

    /// <summary>Network label used in names, the coin native to it, and its badge icon.</summary>
    public static readonly IReadOnlyDictionary<string, (string Label, string Native, string Icon)> Networks = new Dictionary<string, (string, string, string)>
    {
        ["bitcoin"] = ("Bitcoin", "BTC", "btc"), ["ethereum"] = ("ERC-20", "ETH", "eth"),
        ["tron"] = ("TRC-20", "TRX", "trx"), ["bsc"] = ("BEP-20", "BNB", "bnb"),
        ["solana"] = ("Solana", "SOL", "sol"), ["ton"] = ("TON", "TON", "ton"),
        ["polygon"] = ("Polygon", "POL", "pol"), ["arbitrum"] = ("Arbitrum", "ARB", "arb"),
        ["base"] = ("Base", "", "base"), ["litecoin"] = ("Litecoin", "LTC", "ltc"),
        ["dogecoin"] = ("Dogecoin", "DOGE", "doge"), ["xrp"] = ("XRP Ledger", "XRP", "xrp"),
    };
}

/// <summary>AmountUri is a payment link with `{address}` and `{amount}`; without it only "Custom" is offered.
/// AmountWallet is the wallet that opens it.</summary>
public sealed record SupportCurrency(string Symbol, string Network, string Address, string? AmountUri = null, string? AmountWallet = null)
{
    public string Id => $"{Symbol}-{Network}".ToLowerInvariant();
    public bool IsNative => SupportConfig.Networks.TryGetValue(Network, out var n) && n.Native == Symbol;
    /// <summary>SYMBOL(NETWORK), for example "USDT(TRC-20)"; a coin on its own chain is just "BTC".</summary>
    public string Title => IsNative ? Symbol : $"{Symbol}({(SupportConfig.Networks.TryGetValue(Network, out var n) ? n.Label : Network)})";

    /// <summary>What the QR code holds. A preset amount is a payment link; no amount
    /// ("Custom") is the bare address, which every wallet reads.</summary>
    public string? Payload(int? amountUsd) =>
        Address.Length == 0 ? null : amountUsd is not { } sum ? Address
        : AmountUri?.Replace("{address}", Address, StringComparison.Ordinal).Replace("{amount}", sum.ToString(System.Globalization.CultureInfo.InvariantCulture), StringComparison.Ordinal);
}

public static class SupportQr
{
    /// <summary>The grid size every code of one currency shares: the one its longest payload needs.</summary>
    public static int? Version(SupportCurrency currency, IEnumerable<int> amounts)
    {
        var sizes = amounts.Select(a => currency.Payload(a)).Append(currency.Payload(null)).OfType<string>().Select(System.Text.Encoding.UTF8.GetByteCount).ToList();
        return sizes.Count == 0 ? null : QrEncoder.VersionFor(sizes.Max());
    }

    /// <summary>The corner squares, 7 × 7 each, by their upper left module.</summary>
    public static (int X, int Y)[] Corners(int n) => [(0, 0), (n - 7, 0), (0, n - 7)];
    public static bool IsCorner(int x, int y, int n) => Corners(n).Any(c => x >= c.X && x < c.X + 7 && y >= c.Y && y < c.Y + 7);

    /// <summary>Share of the side the middle icon takes; no modules are drawn under it.</summary>
    public const double LogoShare = 0.2;
    public static bool IsUnderLogo(int x, int y, int n)
    {
        double dx = x + 0.5 - n / 2.0, dy = y + 0.5 - n / 2.0;
        return Math.Sqrt(dx * dx + dy * dy) < n * LogoShare / 2 + 0.7;
    }
}

/// <summary>A small QR encoder: byte mode, error correction H, versions 1–15. The size and the mask are fixed
/// by the caller, so codes of one window share their grid and can turn into one another. Port of QREncoder.swift.</summary>
public static class QrEncoder
{
    static readonly int[] EccPerBlock = [17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24];
    static readonly int[] BlockCount = [1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18];

    static int RawCodewords(int v)
    {
        var bits = (16 * v + 128) * v + 64;
        if (v >= 2)
        {
            var n = v / 7 + 2;
            bits -= (25 * n - 10) * n - 55;
            if (v >= 7) bits -= 36;
        }
        return bits / 8;
    }

    static int DataCodewords(int v) => RawCodewords(v) - EccPerBlock[v - 1] * BlockCount[v - 1];

    /// <summary>The smallest version that holds that many bytes.</summary>
    public static int? VersionFor(int bytes)
    {
        for (var v = 1; v <= 15; v++) if (bytes * 8 + 4 + (v < 10 ? 8 : 16) <= DataCodewords(v) * 8) return v;
        return null;
    }

    static byte Multiply(byte x, byte y)
    {
        var z = 0;
        for (var i = 7; i >= 0; i--)
        {
            z = (z << 1) ^ ((z >> 7) * 0x11D);
            z ^= ((y >> i) & 1) * x;
        }
        return (byte)z;
    }

    static byte[] Remainder(byte[] data, int degree)
    {
        var divisor = new byte[degree];
        divisor[^1] = 1;
        byte root = 1;
        for (var i = 0; i < degree; i++)
        {
            for (var j = 0; j < degree; j++)
            {
                divisor[j] = Multiply(divisor[j], root);
                if (j + 1 < degree) divisor[j] ^= divisor[j + 1];
            }
            root = Multiply(root, 2);
        }
        var result = new byte[degree];
        foreach (var b in data)
        {
            var factor = (byte)(b ^ result[0]);
            result = [.. result[1..], 0];
            for (var i = 0; i < degree; i++) result[i] ^= Multiply(divisor[i], factor);
        }
        return result;
    }

    static byte[] Codewords(byte[] text, int v)
    {
        var bits = new List<bool>();
        void Append(int value, int length) { for (var i = length - 1; i >= 0; i--) bits.Add(((value >> i) & 1) == 1); }
        var capacity = DataCodewords(v);
        Append(4, 4);
        Append(text.Length, v < 10 ? 8 : 16);
        foreach (var b in text) Append(b, 8);
        Append(0, Math.Min(4, capacity * 8 - bits.Count));
        Append(0, (8 - bits.Count % 8) % 8);
        for (var pad = 0xEC; bits.Count < capacity * 8; pad ^= 0xEC ^ 0x11) Append(pad, 8);
        var data = bits.Chunk(8).Select(c => (byte)c.Aggregate(0, (a, b) => a << 1 | (b ? 1 : 0))).ToArray();

        // Split into blocks (the last ones are one byte longer), add the correction bytes and interleave.
        int blocks = BlockCount[v - 1], ecc = EccPerBlock[v - 1], raw = RawCodewords(v);
        int shorter = blocks - raw % blocks, shortData = raw / blocks - ecc, offset = 0;
        var parts = new List<byte[]>();
        for (var b = 0; b < blocks; b++)
        {
            var length = shortData + (b < shorter ? 0 : 1);
            parts.Add(data[offset..(offset + length)]);
            offset += length;
        }
        var checks = parts.Select(p => Remainder(p, ecc)).ToList();
        var result = new List<byte>();
        for (var i = 0; i <= shortData; i++) result.AddRange(parts.Where(p => i < p.Length).Select(p => p[i]));
        for (var i = 0; i < ecc; i++) result.AddRange(checks.Select(c => c[i]));
        return [.. result];
    }

    /// <summary>Dark squares [row, column], row 0 at the top, without a quiet zone.</summary>
    public static bool[,]? Grid(string text, int v)
    {
        var bytes = System.Text.Encoding.UTF8.GetBytes(text);
        if (v is < 1 or > 15 || VersionFor(bytes.Length) is not { } smallest || v < smallest) return null;
        var n = v * 4 + 17;
        bool[,] dark = new bool[n, n], taken = new bool[n, n];
        void Set(int x, int y, bool on)
        {
            if (x < 0 || y < 0 || x >= n || y >= n) return;
            dark[y, x] = on;
            taken[y, x] = true;
        }
        static bool Bit(int value, int i) => ((value >> i) & 1) == 1;
        for (var i = 0; i < n; i++) { Set(6, i, i % 2 == 0); Set(i, 6, i % 2 == 0); }
        foreach (var (cx, cy) in new[] { (3, 3), (n - 4, 3), (3, n - 4) })
            for (var dy = -4; dy <= 4; dy++)
                for (var dx = -4; dx <= 4; dx++)
                    Set(cx + dx, cy + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) is not (2 or 4));
        if (v >= 2)
        {
            var count = v / 7 + 2;
            var step = (v * 4 + count * 2 + 1) / (count * 2 - 2) * 2;
            var places = new List<int> { 6 };
            for (var i = 0; i < count - 1; i++) places.Insert(1, n - 7 - i * step);
            for (var i = 0; i < count; i++)
                for (var j = 0; j < count; j++)
                {
                    if ((i, j) == (0, 0) || (i, j) == (0, count - 1) || (i, j) == (count - 1, 0)) continue;
                    for (var dy = -2; dy <= 2; dy++)
                        for (var dx = -2; dx <= 2; dx++)
                            Set(places[i] + dx, places[j] + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);
                }
        }
        // Format: level H and mask 0.
        const int format = 2 << 3;
        var rem = format;
        for (var i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >> 9) * 0x537);
        var f = (format << 10 | rem) ^ 0x5412;
        for (var i = 0; i <= 5; i++) Set(8, i, Bit(f, i));
        Set(8, 7, Bit(f, 6)); Set(8, 8, Bit(f, 7)); Set(7, 8, Bit(f, 8));
        for (var i = 9; i < 15; i++) Set(14 - i, 8, Bit(f, i));
        for (var i = 0; i < 8; i++) Set(n - 1 - i, 8, Bit(f, i));
        for (var i = 8; i < 15; i++) Set(8, n - 15 + i, Bit(f, i));
        Set(8, n - 8, true);
        if (v >= 7)
        {
            var r = v;
            for (var i = 0; i < 12; i++) r = (r << 1) ^ ((r >> 11) * 0x1F25);
            var info = v << 12 | r;
            for (var i = 0; i < 18; i++)
            {
                int a = n - 11 + i % 3, b = i / 3;
                Set(a, b, Bit(info, i)); Set(b, a, Bit(info, i));
            }
        }
        // Data in two-column zigzags from the lower right, mask 0 applied.
        var data = Codewords(bytes, v);
        for (int i = 0, right = n - 1; right >= 1; right -= 2)
        {
            if (right == 6) right = 5;
            for (var step = 0; step < n; step++)
                for (var j = 0; j < 2; j++)
                {
                    int x = right - j, y = ((right + 1) & 2) == 0 ? n - 1 - step : step;
                    if (taken[y, x]) continue;
                    var on = i < data.Length * 8 && ((data[i >> 3] >> (7 - (i & 7))) & 1) == 1;
                    dark[y, x] = on != ((x + y) % 2 == 0);
                    i++;
                }
        }
        return dark;
    }
}
