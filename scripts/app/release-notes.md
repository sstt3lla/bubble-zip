## What's new in 2.7.1

- Choosing another VPN server no longer restarts the service. Only the VPN's own connections move to the new server
- After an update of the subscription the chosen server stays the same one, even if the provider changed the order of the list. IP scores stay with their servers too
- “Auto (cleanest)” changes the server only for one better by 10 points, so one lookup that did not answer no longer drops connections
- Rules that need a new database can download it
- “The wall is up” is now shown only when the Mac's firewall really holds the rules. If it does not, the app says so and offers Repair
- Fixed: the app could quit when an AI agent disconnected before the answer

### Package
- Universal installer for macOS 26 and later (Apple Silicon and Intel)
- Everything is inside: sing-box 1.14.9, Xray-core 26.11.9 and the rule databases. Nothing to download after installing
