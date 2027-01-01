#!/bin/bash
# Downloads what the Linux app ships and checks it against scripts/app/vendor.lock: sing-box, Xray and the rule databases.
# Usage: fetch-vendor.sh amd64|arm64 <folder>. Nothing downloaded is executed.
set -euo pipefail
ARCH="$1"; OUT="$2"
# shellcheck disable=SC1091
source "$(cd "$(dirname "$0")/../.." && pwd)/scripts/app/vendor.lock"
case "$ARCH" in amd64) xr=64 ;; arm64) xr=arm64-v8a ;; *) echo "amd64 or arm64" >&2; exit 2 ;; esac
mkdir -p "$OUT/engines" "$OUT/rules"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP:?}"' EXIT
get() { # url sha256 file
    curl -fsSL --retry 6 --retry-delay 20 -o "$3" "$1"
    echo "$2  $3" | sha256sum --check --quiet || { echo "checksum mismatch: $1" >&2; exit 1; }
}
sha="SINGBOX_SHA256_linux_$ARCH"; name="sing-box-$SINGBOX_VERSION-linux-$ARCH"
get "https://github.com/SagerNet/sing-box/releases/download/v$SINGBOX_VERSION/$name.tar.gz" "${!sha}" "$TMP/sb.tar.gz"
tar -xzf "$TMP/sb.tar.gz" -C "$TMP"
install -m 755 "$TMP/$name/sing-box" "$OUT/engines/sing-box"; install -m 644 "$TMP/$name/LICENSE" "$OUT/engines/sing-box.LICENSE"
sha="XRAY_SHA256_linux_$ARCH"
get "https://github.com/XTLS/Xray-core/releases/download/v$XRAY_VERSION/Xray-linux-$xr.zip" "${!sha}" "$TMP/xr.zip"
unzip -q "$TMP/xr.zip" xray LICENSE -d "$TMP/xr"
install -m 755 "$TMP/xr/xray" "$OUT/engines/xray"; install -m 644 "$TMP/xr/LICENSE" "$OUT/engines/xray.LICENSE"
for entry in $RULE_SETS; do
    tag="${entry%%=*}"; repo=sing-geosite; commit="$GEOSITE_COMMIT"
    case "$tag" in geoip-*) repo=sing-geoip; commit="$GEOIP_COMMIT" ;; esac
    get "https://raw.githubusercontent.com/SagerNet/$repo/$commit/$tag.srs" "${entry##*=}" "$OUT/rules/$tag.srs"
done
