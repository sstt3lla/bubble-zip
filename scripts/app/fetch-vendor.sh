#!/bin/bash
# Downloads what the app ships from the Bubble Zip kit's sources and checks it:
#   - sing-box (the kit's tested version) for Apple silicon and Intel,
#     joined into one universal binary;
#   - the rule databases (.srs) the default rules use, pinned to a commit.
# Output: build/vendor/ (ignored by git). Checksums: scripts/app/vendor.lock.
# Nothing downloaded is executed here.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${ROOT}/build/vendor"
LOCK="${ROOT}/scripts/app/vendor.lock"
# shellcheck disable=SC1090
source "${LOCK}"

mkdir -p "${OUT}/rules"
TMP="$(mktemp -d /tmp/bz-vendor.XXXXXX)"
trap 'rm -rf "${TMP:?}"' EXIT

check() { # file sha256
    local got
    got="$(shasum -a 256 "$1" | awk '{print $1}')"
    [ "${got}" = "$2" ] || { echo "checksum mismatch: $1 (got ${got}, want $2)" >&2; exit 1; }
}

if [ ! -x "${OUT}/sing-box" ] || [ "$(cat "${OUT}/sing-box.version" 2>/dev/null)" != "${SINGBOX_VERSION}" ]; then
    for arch in arm64 amd64; do
        name="sing-box-${SINGBOX_VERSION}-darwin-${arch}"
        echo "== ${name}.tar.gz"
        curl -fsSL -o "${TMP}/${name}.tar.gz" \
            "https://github.com/SagerNet/sing-box/releases/download/v${SINGBOX_VERSION}/${name}.tar.gz"
        sha_var="SINGBOX_SHA256_${arch}"
        check "${TMP}/${name}.tar.gz" "${!sha_var}"
        mkdir -p "${TMP}/${arch}"
        tar -xzf "${TMP}/${name}.tar.gz" -C "${TMP}/${arch}"
    done
    lipo -create -output "${OUT}/sing-box" \
        "${TMP}/arm64/sing-box-${SINGBOX_VERSION}-darwin-arm64/sing-box" \
        "${TMP}/amd64/sing-box-${SINGBOX_VERSION}-darwin-amd64/sing-box"
    chmod 755 "${OUT}/sing-box"
    cp "${TMP}/arm64/sing-box-${SINGBOX_VERSION}-darwin-arm64/LICENSE" "${OUT}/sing-box.LICENSE" 2>/dev/null || true
    echo "${SINGBOX_VERSION}" > "${OUT}/sing-box.version"
fi

for entry in ${RULE_SETS}; do
    tag="${entry%%=*}"; sha="${entry##*=}"
    repo="sing-geosite"; commit="${GEOSITE_COMMIT}"
    case "${tag}" in geoip-*) repo="sing-geoip"; commit="${GEOIP_COMMIT}" ;; esac
    dst="${OUT}/rules/${tag}.srs"
    if [ ! -f "${dst}" ]; then
        curl -fsSL -o "${dst}" "https://raw.githubusercontent.com/SagerNet/${repo}/${commit}/${tag}.srs"
    fi
    if [ "${sha}" = "-" ]; then echo "${tag}=$(shasum -a 256 "${dst}" | awk '{print $1}')  (pin it in vendor.lock)"; else check "${dst}" "${sha}"; fi
done
echo "== vendor ready: ${OUT}"
lipo -info "${OUT}/sing-box"
