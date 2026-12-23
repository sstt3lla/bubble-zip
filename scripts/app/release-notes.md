## What's new in 2.7.1

- VPN server choice “Auto (cleanest)”: Bubble Zip measures the IP score of the servers with a check mark and uses the best one. “Auto (fastest)” works as before
- Settings → Preferences: language (Automatic, Русский, English) and theme (Automatic, Light, Dark)
- Every item in Settings has a coloured icon; help is in Settings → Help, no longer at the top of the window
- Fixed: all connections on the Mac were dropped every few seconds while protection was on (2.5.0–2.6.2). Sites stopped opening with the status “Connected”, or the app showed “No Connection”
- The wall now drops old connections only when it was not standing before
- Choosing another VPN server no longer restarts the service. Only the VPN's own connections move to the new server
- After an update of the subscription the chosen server stays the same one, even if the provider changed the order of the list. IP scores stay with their servers too
- “Auto (cleanest)” changes the server only for one better by 10 points, so one lookup that did not answer no longer drops connections
- Rules that need a new database can download it
- “The wall is up” is now shown only when the Mac's firewall really holds the rules. If it does not, the app says so and offers Repair
- Fixed: the app could quit when an AI agent disconnected before the answer

### Package
- Universal installer for macOS 26 and later (Apple Silicon and Intel)
- Everything is inside: sing-box 1.14.9, Xray-core 26.11.9 and the rule databases. Nothing to download after installing
