#!/bin/bash
# Builds the installer on Windows (Git Bash): windows/installer/build.sh x64|arm64
# Needs the .NET 10 SDK and Inno Setup 6.3 or later. Result: build/Bubble-Zip-<version>-<arch>.exe and .sha256
set -euo pipefail
cd "$(dirname "$0")/../.."
ARCH="${1:?x64 or arm64}"
VERSION="$(tr -d '[:space:]' < VERSION)"
OUT="build/windows-${ARCH}"
rm -rf "${OUT}"
mkdir -p "${OUT}"
for p in Service Mcp App; do
    dotnet publish "windows/src/BubbleZip.${p}" -c Release -r "win-${ARCH}" --self-contained -p:PublishReadyToRun=true \
        -p:DebugType=none -o "${OUT}" --nologo -v q
done
windows/scripts/fetch-vendor.sh "${ARCH}" "${PWD}/${OUT}"
cp LICENSE "${OUT}/LICENSE.txt"
for f in BubbleZip.exe BubbleZipService.exe bubblezip-mcp.exe engines/sing-box.exe engines/xray.exe rules/geosite-category-ru.srs; do
    [ -s "${OUT}/${f}" ] || { echo "missing ${f}" >&2; exit 1; }
done
ISCC="$(command -v iscc || ls "/c/Program Files (x86)/Inno Setup 6/ISCC.exe")"
MSYS2_ARG_CONV_EXCL='*' "${ISCC}" /Qp "/DAppVersion=${VERSION}" "/DArch=${ARCH}" "/DSource=$(cygpath -w "${PWD}/${OUT}")" "/O$(cygpath -w "${PWD}/build")" "windows\\installer\\BubbleZip.iss"
cd build
sha256sum "Bubble-Zip-${VERSION}-${ARCH}.exe" | tee "Bubble-Zip-${VERSION}-${ARCH}.exe.sha256"
ls -l "Bubble-Zip-${VERSION}-${ARCH}.exe"
