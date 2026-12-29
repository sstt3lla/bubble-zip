# Support window: currencies, icons and QR codes

Follow these rules when you add a currency or change a code. Data: `Sources/BubbleZip/Resources/Support/support.json`; drawing and payloads: `Sources/BubbleZipCore/SupportPayments.swift`; `swift test --filter SupportTests` reads every code back.

## Adding a currency

1. Take the address from the project owner. Never invent, guess or copy one from an example.
2. Add an entry: `symbol` (ticker), `network` (a key of `SupportConfig.networks`), `address`.
3. Add `amountURI` only if the link has been tried on a real phone and opens the right coin, network, address and amount. Without it the window offers "Custom" only.
4. Run the tests, then scan each code with a phone before release.

## Payment by card

`cardURL` in the same file is a page that opens in the browser. It has its own button under the card and no code: the code always holds an address. Without `cardURL` there is no button.

## Names

`SYMBOL(NETWORK)`, no spaces: `USDT(TRC-20)`, `USDC(Solana)`, `ETH(Arbitrum)`. A coin on its own chain is just the symbol: `BTC`, `TON`. The app builds the name; it is not written in the file.

Token networks use the standard's name (TRC-20, ERC-20, BEP-20); others use the chain's name.

## What the code holds

- **A preset amount:** `amountURI` with `{address}` and `{amount}` filled in. The amount is in the coin, so presets in dollars are only right for stablecoins (USDT, USDC). Do not add `amountURI` to other coins.
- **Custom:** the bare address. Every wallet and exchange reads it; the sender types the amount.

TRON has no common payment-link standard. The USDT(TRC-20) presets use Trust Wallet's send link (`asset=c195_t<contract>`), so they work with Trust Wallet only, and the window says so. The token contract is Tether's `TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t`.

## Code style

- Error correction **H** (the icon covers the middle).
- The app builds the code itself (`QREncoder.swift`): every code of one currency has the same grid size and mask, so switching the amount changes only the modules that differ.
- Near-black modules straight on a light grey card, also in dark mode. No white plate; the card is the quiet zone.
- Modules are slightly rounded squares; the three corner squares have rounded corners.
- The coin icon with its network badge sits in the middle, 20 % of the side; no modules are drawn under it.
- Switching flows like ink for 1 second (`SupportQRView.swift`); what both codes share does not move. Off with Reduce Motion.
- Shown at 216 pt. Do not replace the drawn code with a picture file.

## Icons

- `coin-<symbol>.svg` next to `support.json`, one file per coin; network badges reuse these files.
- 32 × 32 view box, a full disc of radius 16 in the brand colour, a white mark inside the middle 20 × 20. No gradients, no text elements.
- The marks are our own simplified drawings for identification, not official artwork.
- Badge: the network's disc, 46 % of the coin, lower right and hanging 5 % past it, with a white ring. None for a coin on its own chain.
