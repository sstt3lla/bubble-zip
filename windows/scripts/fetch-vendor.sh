#!/bin/bash
# Downloads what the Windows and Linux apps ship and checks it against scripts/app/vendor.lock:
# sing-box, Xray and the rule databases. Usage: fetch-vendor.sh x64|arm64 <folder> [windows|linux]
# Runs in the Git Bash of a GitHub Windows runner and on a Mac. Nothing downloaded is executed.
set -euo pipefail
ARCH="$1"; OUT="$2"; SYSTEM="${3:-windows}"; EXE=.exe; PACK=zip
[ "${SYSTEM}" = linux ] && EXE="" PACK=tar.gz
# shellcheck disable=SC1091
source "$(cd "$(dirname "$0")/../.." && pwd)/scripts/app/vendor.lock"
case "${ARCH}" in x64) sb=amd64 xr=64 ;; arm64) sb=arm64 xr=arm64-v8a ;; *) echo "x64 or arm64" >&2; exit 2 ;; esac
mkdir -p "${OUT}/engines" "${OUT}/rules"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT

get() { # url sha256 file
    curl -fsSL --retry 3 -o "$3" "$1"
    local got
    got="$( (sha256sum "$3" 2>/dev/null || shasum -a 256 "$3") | awk '{print $1}' | tr -d '\\')"
    [ "${got}" = "$2" ] || { echo "checksum mismatch: $1 (got ${got}, want $2)" >&2; exit 1; }
}

unpack() { # archive folder: the tar of Windows and of macOS reads zip, the one in Git Bash does not
    if [ "${SYSTEM}" = linux ] && [ "${1##*.}" = zip ]; then unzip -q "${TMP}/$1" -d "$2"; return; fi
    local tar=tar
    [ -x /c/Windows/System32/tar.exe ] && tar=/c/Windows/System32/tar.exe
    mkdir -p "$2"
    (cd "$2" && "${tar}" -xf "../$1")
}

sha="SINGBOX_SHA256_${SYSTEM}_${ARCH}"
name="sing-box-${SINGBOX_VERSION}-${SYSTEM}-${sb}"
get "https://github.com/SagerNet/sing-box/releases/download/v${SINGBOX_VERSION}/${name}.${PACK}" "${!sha}" "${TMP}/sb.${PACK}"
unpack "sb.${PACK}" "${TMP}/sb"
cp "${TMP}/sb/${name}/sing-box${EXE}" "${OUT}/engines/"; cp "${TMP}/sb/${name}/LICENSE" "${OUT}/engines/sing-box.LICENSE"

sha="XRAY_SHA256_${SYSTEM}_${ARCH}"
get "https://github.com/XTLS/Xray-core/releases/download/v${XRAY_VERSION}/Xray-${SYSTEM}-${xr}.zip" "${!sha}" "${TMP}/xr.zip"
unpack xr.zip "${TMP}/xr"
cp "${TMP}/xr/xray${EXE}" "${OUT}/engines/"; cp "${TMP}/xr/LICENSE" "${OUT}/engines/xray.LICENSE"

for entry in ${RULE_SETS}; do
    tag="${entry%%=*}"
    repo="sing-geosite"; commit="${GEOSITE_COMMIT}"
    case "${tag}" in geoip-*) repo="sing-geoip"; commit="${GEOIP_COMMIT}" ;; esac
    get "https://raw.githubusercontent.com/SagerNet/${repo}/${commit}/${tag}.srs" "${entry##*=}" "${OUT}/rules/${tag}.srs"
done
echo "== ${SYSTEM} ${ARCH} vendor files ready: ${OUT}"
