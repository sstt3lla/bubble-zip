#!/bin/bash
# Builds the installer package build/Bubble-Zip-<version>.pkg from
# build/Bubble Zip.app (run scripts/app/fetch-vendor.sh and build-app.sh first,
# or pass --build to do both). Nothing is installed on this Mac.
#   PKG_SIGN_IDENTITY  "Developer ID Installer: …" to sign the package (optional)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${ROOT}/build"
APP="${OUT}/Bubble Zip.app"
HERE="${ROOT}/scripts/app/pkg"
if [ "${1:-}" = "--build" ]; then
    "${ROOT}/scripts/app/fetch-vendor.sh"
    "${ROOT}/scripts/app/build-app.sh" release
fi
[ -d "${APP}" ] || { echo "no ${APP}; run with --build" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")"
[ -x "${APP}/Contents/Resources/xray" ] || { echo "the app has no Xray inside" >&2; exit 1; }
[ -x "${APP}/Contents/Resources/sing-box" ] || { echo "the app has no sing-box inside" >&2; exit 1; }
ls "${APP}/Contents/Resources/rules/"*.srs >/dev/null 2>&1 || { echo "the app has no rule databases inside" >&2; exit 1; }

WORK="${OUT}/pkg-work"
rm -rf "${WORK:?}"
mkdir -p "${WORK}/root/Applications"
# No extended attributes: pkgbuild would store them as ._ files, which break
# the app's code signature after installation.
ditto --noextattr --noqtn --norsrc "${APP}" "${WORK}/root/Applications/Bubble Zip.app"
xattr -cr "${WORK}/root"
codesign --verify --deep --strict "${WORK}/root/Applications/Bubble Zip.app"

# The app must land in /Applications, never be moved to another copy's place.
pkgbuild --analyze --root "${WORK}/root" "${WORK}/component.plist" >/dev/null
for key in BundleIsRelocatable BundleIsVersionChecked; do
    /usr/libexec/PlistBuddy -c "Delete :0:${key}" "${WORK}/component.plist" 2>/dev/null || true
    /usr/libexec/PlistBuddy -c "Add :0:${key} bool false" "${WORK}/component.plist"
done

COPYFILE_DISABLE=1 pkgbuild --root "${WORK}/root" \
    --component-plist "${WORK}/component.plist" \
    --scripts "${HERE}/scripts" \
    --identifier com.bubblezip.app.pkg \
    --version "${VERSION}" \
    --install-location / \
    --ownership recommended \
    "${WORK}/BubbleZip-component.pkg"

cat > "${WORK}/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Bubble Zip</title>
    <welcome file="welcome.html" mime-type="text/html"/>
    <conclusion file="conclusion.html" mime-type="text/html"/>
    <options customize="never" require-scripts="true" hostArchitectures="arm64,x86_64"/>
    <domains enable_localSystem="true" enable_anywhere="false" enable_currentUserHome="false"/>
    <volume-check>
        <allowed-os-versions><os-version min="26.0"/></allowed-os-versions>
    </volume-check>
    <choices-outline>
        <line choice="default"><line choice="com.bubblezip.app.pkg"/></line>
    </choices-outline>
    <choice id="default"/>
    <choice id="com.bubblezip.app.pkg" visible="false"><pkg-ref id="com.bubblezip.app.pkg"/></choice>
    <pkg-ref id="com.bubblezip.app.pkg" version="${VERSION}" onConclusion="none">BubbleZip-component.pkg</pkg-ref>
</installer-gui-script>
XML

PKG="${OUT}/Bubble-Zip-${VERSION}.pkg"
SIGN=()
[ -n "${PKG_SIGN_IDENTITY:-}" ] && SIGN=(--sign "${PKG_SIGN_IDENTITY}")
productbuild --distribution "${WORK}/distribution.xml" \
    --resources "${HERE}/resources" \
    --package-path "${WORK}" \
    ${SIGN[@]+"${SIGN[@]}"} \
    "${PKG}"
rm -rf "${WORK:?}"
(cd "${OUT}" && shasum -a 256 "$(basename "${PKG}")") | tee "${PKG}.sha256"
ls -lh "${PKG}"
