## What's new in 2.7.3

- When the VPN changes its server by itself, open downloads and calls are no longer dropped. Connections move at once only when you pick a server, or when “Auto (cleanest)” leaves one that stopped answering
- Rules starts with the default route and the rule sets again. The routes you chose for single apps and websites are now an ordinary rule set, “My Choices”, at the top of the list: nothing about them changes
- A rule for an app is made from a list of all apps with a search, several at once, and covers every program inside the app. A pasted link becomes a website rule
- Errors of sing-box and Xray are shown with their reason instead of an empty text
- The daily update of rule databases restarts the service only when a database really changed
- “Off” pressed during a start always wins: the steps of the service no longer run at the same time
- Settings changed while the service was stopped are applied when it comes back
- In VPN mode the proxy that is not used is no longer shown as not responding
- Another program’s sing-box is no longer taken for Bubble Zip’s own
- Files of the firewall and the service are replaced in one step, so a power cut cannot leave the Mac without them

### Package
- Universal installer for macOS 26 and later (Apple Silicon and Intel)
- Everything is inside: sing-box 1.14.9, Xray-core 26.11.9 and the rule databases. Nothing to download after installing
