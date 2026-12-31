### [⬇ Скачать для Windows](https://github.com/sstt3lla/bubble-zip/releases/download/v2.7.7/Bubble-Zip-2.7.7-x64.exe)

Windows 10 (1809 и новее) и Windows 11

### [⬇ Скачать для Mac](https://github.com/sstt3lla/bubble-zip/releases/download/v2.7.7/Bubble-Zip-2.7.7.pkg)

macOS 26 и новее, Apple Silicon и Intel

Для ноутбука с Windows на процессоре ARM нужен [другой файл](https://github.com/sstt3lla/bubble-zip/releases/download/v2.7.7/Bubble-Zip-2.7.7-arm64.exe). Если система не даёт открыть установщик, помогут [подсказки для Windows](https://github.com/sstt3lla/bubble-zip/blob/main/windows/INSTALL.md) и [для Mac](https://github.com/sstt3lla/bubble-zip/blob/main/README.md).

## What's new in 2.7.7

- More VPN servers work: VMess, Trojan, Shadowsocks and Hysteria2 next to VLESS, over TCP, WebSocket, gRPC, HTTP/2, HTTPUpgrade, XHTTP and mKCP
- More subscriptions are read: lists of links, base64, JSON of Xray and sing-box, Shadowsocks lists
- Several VPN subscriptions: choose another one with Change on Home. If it cannot start, the previous one keeps working and you see the reason
- One server with wrong settings no longer keeps the others from turning on: it is listed as not supported, with the reason
- Servers whose provider turned off the certificate check are marked Not verified, and Auto leaves them out while it has others
- Setup: after Back the Continue button works again on the Mac, and the app no longer closes on Windows
- VLESS links with an IPv6 address work on the Mac
- Contact support in Telegram from Settings
- If you have 2.7.5 or older, install this version once by hand: updates are signed with a new key since 2.7.6

### Package
- Everything is inside: sing-box 1.14.9, Xray-core 26.11.9 and the rule databases. Nothing to download after installing
