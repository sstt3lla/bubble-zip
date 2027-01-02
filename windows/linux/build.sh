#!/bin/bash
# Builds the package on Ubuntu: windows/linux/build.sh x64|arm64
# Needs the .NET 10 SDK, unzip and dpkg-deb. Result: build/Bubble-Zip-<version>-<amd64|arm64>.deb and .sha256
set -euo pipefail
cd "$(dirname "$0")/../.."
ARCH="${1:?x64 or arm64}"
VERSION="$(tr -d '[:space:]' < VERSION)"
case "${ARCH}" in x64) DEB=amd64 ;; arm64) DEB=arm64 ;; *) echo "x64 or arm64" >&2; exit 2 ;; esac
ROOT="build/linux-${ARCH}"
APP="${ROOT}/opt/bubble-zip"
HERE=windows/linux
rm -rf "${ROOT}"
mkdir -p "${APP}" "${ROOT}"/{DEBIAN,usr/bin,usr/lib/systemd/system,usr/share/applications,usr/share/icons/hicolor/256x256/apps,usr/share/doc/bubble-zip}
for p in ServiceLinux Mcp App; do
    dotnet publish "windows/src/BubbleZip.${p}" -c Release -r "linux-${ARCH}" --self-contained -p:PublishReadyToRun=true \
        -p:DebugType=none -o "${APP}" --nologo -v q
done
windows/scripts/fetch-vendor.sh "${ARCH}" "${PWD}/${APP}" linux
for f in BubbleZip BubbleZipService bubblezip-mcp engines/sing-box engines/xray rules/geosite-category-ru.srs; do
    [ -s "${APP}/${f}" ] || { echo "missing ${f}" >&2; exit 1; }
done
install -m 755 "${HERE}/bubblezip" "${ROOT}/usr/bin/bubblezip"
install -m 755 "${HERE}/turn-off" "${APP}/turn-off"
install -m 644 "${HERE}"/systemd/*.service "${ROOT}/usr/lib/systemd/system/"
install -m 644 "${HERE}"/*.desktop "${ROOT}/usr/share/applications/"
install -m 644 windows/src/BubbleZip.App/Assets/Logo.png "${ROOT}/usr/share/icons/hicolor/256x256/apps/bubble-zip.png"
install -m 644 LICENSE "${ROOT}/usr/share/doc/bubble-zip/copyright"
install -m 755 "${HERE}"/debian/{postinst,prerm,postrm} "${ROOT}/DEBIAN/"
# Only root may change these files: the service trusts the app by its path.
find "${ROOT}" -type d -exec chmod 755 {} +
find "${APP}" -type f -exec chmod 644 {} +
chmod 755 "${APP}"/{BubbleZip,BubbleZipService,bubblezip-mcp,turn-off,engines/sing-box,engines/xray}
cat > "${ROOT}/DEBIAN/control" <<CONTROL
Package: bubble-zip
Version: ${VERSION}
Architecture: ${DEB}
Maintainer: Bubble Zip <noreply@github.com>
Installed-Size: $(du -sk "${ROOT}" | cut -f1)
Depends: adduser, ca-certificates, nftables, systemd, libglib2.0-bin, libnotify-bin, libsecret-tools, pkexec | policykit-1, libc6 (>= 2.35), libstdc++6, libssl3t64 | libssl3, libicu78 | libicu76 | libicu74 | libicu70, libx11-6, libice6, libsm6, libfontconfig1, libxcursor1, libxi6, libxrandr2
Recommends: gnome-keyring
Suggests: gnome-shell-extension-appindicator
Section: net
Priority: optional
Homepage: https://github.com/sstt3lla/bubble-zip
Description: Sends apps and sites through your proxy or VPN
 Apps and sites go the way you choose, and a wall in the firewall
 keeps everything else from going around it.
CONTROL
NAME="Bubble-Zip-${VERSION}-${DEB}.deb"
dpkg-deb --root-owner-group -Zxz --build "${ROOT}" "build/${NAME}"
cd build
sha256sum "${NAME}" | tee "${NAME}.sha256"
ls -l "${NAME}"
