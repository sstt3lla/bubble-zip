#!/bin/bash
# Builds Bubble-Zip-<version>-<arch>.deb. Usage: build.sh [amd64|arm64] [output folder]
# Needs: .NET SDK 10, curl, unzip, dpkg-deb. Everything the app runs is inside the package, .NET included.
#   BZ_SYSTEM_DOTNET=1   smaller: uses the .NET of Ubuntu (dotnet-runtime-10.0) instead of its own
#   BZ_PUBLISHED=<dir>   packs programs that are already built (the live check uses it)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"
ARCH="${1:-$(dpkg --print-architecture)}"; OUT="$(mkdir -p "${2:-$ROOT/build}" && cd "${2:-$ROOT/build}" && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
# Raised when the package changes and the app's version does not; back to 1 with a new VERSION.
REVISION="$(tr -d '[:space:]' < "$HERE/REVISION")"
case "$ARCH" in amd64) rid=linux-x64 ;; arm64) rid=linux-arm64 ;; *) echo "amd64 or arm64" >&2; exit 2 ;; esac
P="$(mktemp -d)"; trap 'rm -rf "${P:?}"' EXIT
chmod 755 "$P"; LIB="$P/usr/lib/bubblezip"; mkdir -p "$LIB"
if [ -n "${BZ_PUBLISHED:-}" ]; then cp -r "$BZ_PUBLISHED/." "$LIB/"
else
    contained=true; [ -n "${BZ_SYSTEM_DOTNET:-}" ] && contained=false
    for project in windows/src/BubbleZip.App windows/src/BubbleZip.Mcp linux/src/BubbleZip.Service; do
        dotnet publish "$ROOT/$project" -c Release -r "$rid" --self-contained "$contained" -p:DebugType=none -o "$LIB" --nologo -v quiet
    done
fi
# Kept between builds.
VENDOR="$OUT/vendor-$ARCH"
[ -e "$VENDOR/complete" ] || { bash "$HERE/fetch-vendor.sh" "$ARCH" "$VENDOR"; touch "$VENDOR/complete"; }
cp -r "$VENDOR/engines" "$VENDOR/rules" "$LIB/"
install -m 755 "$HERE/files/remove" "$HERE/files/turn-off" "$LIB/"
for f in BubbleZip bubblezip-service bubblezip-mcp engines/sing-box engines/xray rules/geosite-category-ru.srs remove turn-off; do
    [ -s "$LIB/$f" ] || { echo "missing from the package: $f" >&2; exit 1; }
done
install -Dm 644 -t "$P/usr/lib/systemd/system" "$HERE"/files/*.service
install -Dm 644 -t "$P/usr/share/applications" "$HERE"/files/*.desktop
install -Dm 644 "$ROOT/windows/src/BubbleZip.App/Assets/Logo.png" "$P/usr/share/icons/hicolor/256x256/apps/bubble-zip.png"
install -Dm 644 "$HERE/debian/copyright" "$P/usr/share/doc/bubble-zip/copyright"
mkdir -p "$P/usr/bin" "$P/usr/sbin"
ln -s ../lib/bubblezip/BubbleZip "$P/usr/bin/bubble-zip"; ln -s ../lib/bubblezip/bubblezip-mcp "$P/usr/bin/bubblezip-mcp"; ln -s ../lib/bubblezip/bubblezip-service "$P/usr/sbin/bubblezip-service"
find "$P/usr" -type d -exec chmod 755 {} +; find "$LIB" -type f -perm -u+x -exec chmod 755 {} +; find "$LIB" -type f ! -perm -u+x -exec chmod 644 {} +; chmod -R go-w "$P/usr"
mkdir "$P/DEBIAN"; install -m 755 "$HERE"/debian/{preinst,postinst,prerm,postrm} "$P/DEBIAN/"
dotnet=""; [ -n "${BZ_SYSTEM_DOTNET:-}" ] && dotnet=", dotnet-runtime-10.0"
sed -e "s/@VERSION@/$VERSION-$REVISION/" -e "s/@ARCH@/$ARCH/" -e "s/@DOTNET@/$dotnet/" -e "s/@SIZE@/$(du -sk "$P/usr" | cut -f1)/" "$HERE/debian/control" > "$P/DEBIAN/control"
dpkg-deb --root-owner-group -Zxz --build "$P" "$OUT/Bubble-Zip-$VERSION-$ARCH.deb"
