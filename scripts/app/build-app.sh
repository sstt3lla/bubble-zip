#!/bin/bash
# Builds "Bubble Zip.app" from the Swift package in app/.
#   scripts/app/build-app.sh [debug|release]
# Optional environment:
#   CODESIGN_IDENTITY  "Developer ID Application: …" (default: ad-hoc "-")
#   SING_BOX_BIN       sing-box to ship inside the app (default: build/vendor/sing-box
#                      from scripts/app/fetch-vendor.sh)
#   BZ_ARCHS           architectures (default "arm64 x86_64": one universal app)
#   BZ_UPDATE_REPO     GitHub "owner/repo" for update checks (default sstt3lla/bubble-zip)
#   BZ_LINKS_ACTIVE    "false" turns updates and preset downloads off (default "true")
#   BZ_VERSION         marketing version (default: the file VERSION), BZ_BUILD build number
set -euo pipefail
CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PKG="${ROOT}/app"
OUT="${ROOT}/build"
APP="${OUT}/Bubble Zip.app"
VERSION="${BZ_VERSION:-$(cat "${ROOT}/VERSION")}"
BUILD="${BZ_BUILD:-1}"
if [ -z "${SDKROOT:-}" ]; then
    if [ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ]; then
        export SDKROOT="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    else
        export SDKROOT="$(xcrun --show-sdk-path)"
    fi
fi

ARCH_ARGS=()
for a in ${BZ_ARCHS:-arm64 x86_64}; do ARCH_ARGS+=(--arch "$a"); done
VENDOR="${ROOT}/build/vendor"
SING_BOX_BIN="${SING_BOX_BIN:-${VENDOR}/sing-box}"

# A release is a complete set: sing-box, Xray and the rule databases go inside,
# so nothing is left to download after installing.
if [ "${CONFIG}" = "release" ]; then
    for f in "${SING_BOX_BIN}" "${VENDOR}/xray"; do
        [ -x "$f" ] || { echo "missing $f: run scripts/app/fetch-vendor.sh" >&2; exit 1; }
    done
    ls "${VENDOR}/rules/"*.srs >/dev/null 2>&1 || { echo "missing rule databases: run scripts/app/fetch-vendor.sh" >&2; exit 1; }
fi

echo "== swift build (${CONFIG}, ${BZ_ARCHS:-arm64 x86_64})"
for product in BubbleZip BubbleZipHelper bubblezip-mcp; do
    swift build --package-path "${PKG}" -c "${CONFIG}" "${ARCH_ARGS[@]}" --product "${product}"
done
BIN="$(swift build --package-path "${PKG}" -c "${CONFIG}" "${ARCH_ARGS[@]}" --show-bin-path)"

echo "== assemble ${APP}"
rm -rf "${APP:?}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources" "${APP}/Contents/Library/LaunchDaemons"
cp "${BIN}/BubbleZip" "${APP}/Contents/MacOS/BubbleZip"
cp "${BIN}/BubbleZipHelper" "${APP}/Contents/MacOS/BubbleZipHelper"
cp "${BIN}/bubblezip-mcp" "${APP}/Contents/MacOS/bubblezip-mcp"
RES_BUNDLE="$(find "${BIN}" -maxdepth 1 -name 'BubbleZip_BubbleZip.bundle' | head -1)"
[ -n "${RES_BUNDLE}" ] || { echo "resource bundle not found" >&2; exit 1; }
cp -R "${RES_BUNDLE}" "${APP}/Contents/Resources/"
cp -R "${ROOT}/app/Sources/BubbleZip/Localization/"*.lproj "${APP}/Contents/Resources/"
cp "${ROOT}/scripts/app/release-notes.md" "${APP}/Contents/Resources/" # what is new, said once after an update
if [ -x "${SING_BOX_BIN}" ]; then
    install -m 755 "${SING_BOX_BIN}" "${APP}/Contents/Resources/sing-box"
    mkdir -p "${APP}/Contents/Resources/ThirdParty"
    [ -f "${VENDOR}/sing-box.LICENSE" ] && cp "${VENDOR}/sing-box.LICENSE" "${APP}/Contents/Resources/ThirdParty/sing-box-LICENSE.txt"
    cat > "${APP}/Contents/Resources/ThirdParty/NOTICE.txt" <<NOTICE
Bubble Zip ships sing-box $(cat "${VENDOR}/sing-box.version" 2>/dev/null || echo "") (GPL-3.0-or-later),
unmodified, from https://github.com/SagerNet/sing-box/releases — the source code is available there.
Xray-core $(cat "${VENDOR}/xray.version" 2>/dev/null || echo "") (MPL-2.0), unmodified, from https://github.com/XTLS/Xray-core/releases
— the source code is available there.
Rule databases from https://github.com/SagerNet/sing-geosite and https://github.com/SagerNet/sing-geoip.
NOTICE
else
    echo "warning: no sing-box to ship (run scripts/app/fetch-vendor.sh)" >&2
fi
if [ -x "${VENDOR}/xray" ]; then
    install -m 755 "${VENDOR}/xray" "${APP}/Contents/Resources/xray"
    mkdir -p "${APP}/Contents/Resources/ThirdParty"
    cp "${VENDOR}/xray.LICENSE" "${APP}/Contents/Resources/ThirdParty/xray-LICENSE.txt"
else
    echo "warning: no Xray to ship, XHTTP servers will not work (run scripts/app/fetch-vendor.sh)" >&2
fi
if [ -d "${VENDOR}/rules" ]; then
    mkdir -p "${APP}/Contents/Resources/rules"
    cp "${VENDOR}/rules/"*.srs "${APP}/Contents/Resources/rules/"
fi

ICONSET="${OUT}/AppIcon.iconset"
rm -rf "${ICONSET:?}"
swift "${ROOT}/scripts/app/make-icon.swift" "${ICONSET}"
iconutil -c icns "${ICONSET}" -o "${APP}/Contents/Resources/AppIcon.icns"
rm -rf "${ICONSET:?}"

cat > "${APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.bubblezip.app</string>
    <key>CFBundleName</key><string>Bubble Zip</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
    <key>CFBundleDisplayName</key><string>Bubble Zip</string>
    <key>CFBundleExecutable</key><string>BubbleZip</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>BZUpdateRepository</key><string>${BZ_UPDATE_REPO-sstt3lla/bubble-zip}</string>
    <key>BZLinksActive</key><${BZ_LINKS_ACTIVE:-true}/>
    <key>NSHumanReadableCopyright</key><string>Bubble Zip</string>
</dict>
</plist>
PLIST

cat > "${APP}/Contents/Library/LaunchDaemons/com.bubblezip.app.helper.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>com.bubblezip.app.helper</string>
    <key>BundleProgram</key><string>Contents/MacOS/BubbleZipHelper</string>
    <key>MachServices</key><dict><key>com.bubblezip.app.helper</key><true/></dict>
    <key>AssociatedBundleIdentifiers</key><array><string>com.bubblezip.app</string></array>
</dict>
</plist>
PLIST

echo "== codesign"
IDENTITY="${CODESIGN_IDENTITY:--}"
OPTS=(--force --timestamp=none)
if [ "${IDENTITY}" != "-" ]; then OPTS=(--force --timestamp --options runtime); fi
[ -f "${APP}/Contents/Resources/sing-box" ] && codesign "${OPTS[@]}" --sign "${IDENTITY}" "${APP}/Contents/Resources/sing-box"
[ -f "${APP}/Contents/Resources/xray" ] && codesign "${OPTS[@]}" --sign "${IDENTITY}" "${APP}/Contents/Resources/xray"
codesign "${OPTS[@]}" --sign "${IDENTITY}" --identifier com.bubblezip.app.helper "${APP}/Contents/MacOS/BubbleZipHelper"
codesign "${OPTS[@]}" --sign "${IDENTITY}" --identifier com.bubblezip.app.mcp "${APP}/Contents/MacOS/bubblezip-mcp"
codesign "${OPTS[@]}" --sign "${IDENTITY}" --identifier com.bubblezip.app "${APP}"
codesign --verify --deep --strict "${APP}"
echo "== done: ${APP}"
