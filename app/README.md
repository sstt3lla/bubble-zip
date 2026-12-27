# Bubble Zip — macOS app

Native macOS 26+ menu bar app for the Bubble Zip 2.0 kit (sing-box routing plus pf Leak Protection). SwiftUI, no third-party dependencies.

## Installer (what goes to another Mac)

```bash
scripts/app/build-pkg.sh --build
```

1. `fetch-vendor.sh` downloads sing-box (pinned version, Intel + Apple silicon, checked against `vendor.lock`) and the rule databases into `build/vendor/`.
2. `build-app.sh release` builds the universal app with them inside.
3. `build-pkg.sh` makes `build/Bubble-Zip-<version>.pkg` (and its `.sha256`).

On the other Mac: double-click the package → if macOS refuses an unsigned package, System Settings → Privacy & Security → **Open Anyway** → enter the admin password once. The installer puts the app in /Applications, installs the helper (`/Library/PrivilegedHelperTools/com.bubblezip.app.helper`, launchd job `com.bubblezip.app.helper`, pinned to this app build) and opens Bubble Zip with Setup Assistant. Nothing touches the network until Setup Assistant's last step. Installer log: `/var/log/install.log`.

Uninstall: Settings → Uninstall Bubble Zip (removes the service, Leak Protection and the helper, then offers to move the app to the Trash).

## Build the app only

```bash
scripts/app/build-app.sh release
```

The result is `build/Bubble Zip.app`. Options (environment):

| Variable | Default | Meaning |
|---|---|---|
| `CODESIGN_IDENTITY` | `-` (ad hoc) | `Developer ID Application: …` for a release; turns on the hardened runtime |
| `SING_BOX_BIN` | — | a sing-box binary to ship inside the app (`Contents/Resources/sing-box`); without it the app uses Homebrew's |
| `BZ_UPDATE_REPO` | `sstt3lla/bubble-zip` | GitHub `owner/repo` whose releases the app checks for updates |
| `BZ_VERSION`, `BZ_BUILD` | the file `VERSION`, `1` | marketing version and build number |
| `BZ_LINKS_ACTIVE` | `true` | GitHub links for updates and presets; `false` = placeholders that explain they are not active yet |
| `BZ_ARCHS` | `arm64 x86_64` | architectures of the app |

`SDKROOT` must point at the Xcode SDK when the Command Line Tools SDK is missing (the script sets it).

## Tests

```bash
cd app && swift test
```

The core tests include a parity check: the Swift port of the kit's `build-config.py` must build exactly the same sing-box config as the Python original (fixtures in `Tests/BubbleZipCoreTests/Fixtures`).

## Sandbox

`--sandbox` (or `BZ_SANDBOX=1`) runs the app against a simulated Mac: the service, the wall, system DNS, latency, traffic, subscriptions, rule downloads and updates are all simulated, and data lives in its own folder (`~/Library/Application Support/Bubble Zip Sandbox`, or `--sandbox-dir`). Nothing on the real system is read or changed, no Keychain item is written, notifications and URLs are only logged; IP-score lookups get canned answers. The window shows an orange flask tag next to Support.

```bash
"build/Bubble Zip.app/Contents/MacOS/BubbleZip" --scenario error
```

`--scenario` resets the sandbox to a named state: `demo`, `proxy`, `vpn`, `error`, `vpn-error`, `paused`, `off`, `not-installed`, `fresh`, `leak-reset`, `dns-reset`, `other-vpn`, `service-stopped`, `update`, `conflicts`, `ip-flagged` (the proxy's exit address looks flagged). While it runs, `world.json` in the sandbox folder can be edited (break a proxy with latency `-1`, set `anchorInPFConf` to `false`…); the app picks it up within seconds.

Other switches: `--tab home|connections|rules|settings`, `--rule-set <name>`, `--sheet add|edit-proxy|score|score-low|rule|rule-apps|log|update`, `--setup <step>` (0 welcome, 1 connection, 2 check, 3 test, 4 turn on), `--appearance dark`, `--then <mode|pause|resume|error|heal|install|fail-install>` (repeatable, every 2.5 s), `--open-menu`, `--mascot-idle blink|double-blink|glance|breath|hop|doze`, `--reveal` (links shown in place), `--reveal-captured` (the same, visible to screenshots; sandbox only), `--window-height <pt>`.

`scripts/app/snapshot.sh <out.png> <scenario> [args…]` launches a scenario and captures it.

## What is already on the Mac

Setup Assistant's step “Check This Mac” (and Home, every minute while installed) looks for what would clash and offers a fix per item; nothing changes unless the user ticks it:

| Found | Fix | Undone on uninstall |
|---|---|---|
| The kit installed by its scripts | import its proxy and subscription, take over its service (same paths), move its hourly updater and `sb` aside | yes |
| Another sing-box (Homebrew service or process) — blocks | stop and disable it | no |
| Connected VPN (System Settings) | disconnect | no |
| VPN or proxy app running (Clash, V2rayU, Happ, Hiddify, NordVPN…) | quit it | no |
| System proxy left by another app | turn it off (saved) | yes |
| Port 1088 / 1089 / 1090 / 1091 / 19090 busy — blocks | quit the owner if known | — |
| Network filter (system extension) | explained | — |
| DNS from the router | set 1.1.1.1 (saved) | yes |
| Tailscale | compatible (100.64.0.0/10 goes direct) | — |

Sandbox: `--scenario conflicts` puts all of them on the simulated Mac.

## AI agents (MCP)

Bubble Zip includes an MCP server for AI agents: `/Applications/Bubble Zip.app/Contents/MacOS/bubblezip-mcp` (stdio). Settings → AI Agents → Connect an agent shows ready lines for Claude Code, Codex and JSON configs, for example:

```bash
claude mcp add --scope user bubble-zip -- "/Applications/Bubble Zip.app/Contents/MacOS/bubblezip-mcp"
```

The bridge talks to the running app over `~/Library/Application Support/Bubble Zip/agent.sock` (0600, same user only) and starts the app if needed. The app answers: 9 read tools (`get_guide`, `get_status`, `list_connections`, `get_rules`, `get_traffic`, `get_live_connections`, `get_log`, `explain_route`, `test_connection`) and, with the “Edit rules” permission, the rule tools and `request_change`. Agents never turn protection on or off, pause it or switch the mode, the active connection or the server: `request_change` only asks, the user approves or declines on Home, and the agent reads the outcome in `get_status → change_request`. Rule edits work in every mode and never start or stop protection. Secrets never leave the app: answers carry no secret fields, and a final pass replaces any known secret value or credential-looking text with `‹secret:…›`. The guide agents get is `AgentGuide` in `Sources/BubbleZipCore/Agent/AgentTools.swift`. Every change is listed in Settings → AI Agents → Activity, with Undo.

In the sandbox, add `--sandbox` to the bridge command.

## IP score

The trophy tag on Home and in Connections is the author's ip-passport method: the exit address (api.ipapi.is), then RIPEstat route, prefix and WHOIS, ipapi.is, IP2Location, ip-api.com, ipinfo.io and Scamalytics, compared field by field (`Sources/BubbleZipCore/IPPassport.swift`). All requests go through the connection itself: the service config has two local ports for it, 127.0.0.1:1090 → the proxy and 1091 → the VPN, routed before any rule. The exit address is re-read every 30 minutes; the full check runs when it changes, when the connection or server changes, and otherwise once a day, only while protection is on. Only a hash and the masked address are kept (`ip-scores.json`, 0600).

## Support

The Support button (top right) reads `Sources/BubbleZip/Resources/Support/support.json`: amounts, currencies, addresses, the QR content (`uri` with `{address}` and `{amount}`) or a ready `qrImage`. An empty address shows the QR placeholder.

## Layout

| Path | What |
|---|---|
| `Sources/BubbleZipCore` | models, link parser (SOCKS5, HTTP, VLESS, subscriptions), `KitConfigBuilder` (port of `build-config.py`), `KitExporter` (app data → kit formats), storage (Keychain + `state.json`), engines (`SystemEngine`, `SandboxEngine`), Clash API client, update check, helper XPC protocol |
| `Sources/BubbleZip` | the app: `AppModel`, menu bar menu (AppKit `NSStatusItem`), notifications, updater, views per tab, mascot and glow animations |
| `Sources/BubbleZipCore/Agent` | agent API: tools and guide, `AgentService`, `Redactor`, `RouteExplainer`, socket server/client, MCP protocol |
| `Sources/BubbleZipMCP` | `bubblezip-mcp`, the MCP bridge executable |
| `Sources/BubbleZipHelper` | privileged helper (`SMAppService.daemon`, XPC): the kit's root steps — install.sh, `sb on/off/reload`, uninstall.sh |
| `Tests/BubbleZipCoreTests` | core tests and kit parity fixtures |

## How it maps to the kit

The app drives the same service as the kit (`com.local.singbox`, `/Library/Application Support/singbox`, anchor `com.local.singbox`, group `_singbox`, `utun99`), so the kit's `sb` keeps working next to it. Config flow: app data → `routes.json` + proxies (kit formats) → `KitConfigBuilder` → sing-box config with a Clash API on `127.0.0.1:19090` → helper copies it and the rule databases into root-owned folders and restarts the service. Pause and Off always stop sing-box and drop the wall together; the wall always goes up before sing-box starts.

## A release is a complete set

The package carries everything the app runs: the app, the helper, `bubblezip-mcp`, sing-box, Xray and the rule databases. Users download nothing else. A release build and the package script fail when a part is missing: do not remove those checks. A new dependency goes into `fetch-vendor.sh`, `vendor.lock`, the bundle and these checks.

## How to release

1. Raise the version (`build-app.sh`, `AppModel.swift`, `BubbleZipMCP/main.swift`, both READMEs), write `scripts/app/release-notes.md`, merge into `main`.
2. On a Mac, on the latest `main`: `scripts/app/release.sh <version>`. It tests, builds the universal package, uploads it to a draft release and starts `publish.yml`.
3. `publish.yml` runs on Linux: it checks the package against the checksum from step 2, signs it with the update key (a secret of the environment `release` that never leaves GitHub; the owner approves every run) and publishes. A published version is never replaced.

No Mac at hand: push the tag `v<version>` and run `release.yml` by hand on `main`; it builds on a GitHub Mac runner.

## Before a public release

1. Choose the GitHub repository; set `BZ_UPDATE_REPO` and `BZ_LINKS_ACTIVE=true`; publish releases with a `Bubble-Zip-<version>.pkg` asset (a `.zip` works only for Developer ID builds).
2. Optional: sign with a Developer ID (`CODESIGN_IDENTITY`, `PKG_SIGN_IDENTITY`), notarize and staple, so macOS opens the package without “Open Anyway”.
3. sing-box is GPL-3.0: `Contents/Resources/ThirdParty/` carries its license and where its source is.
