#!/bin/bash
# Releases Bubble Zip from this Mac:
#   scripts/app/release.sh <version>
# Tests, builds the universal package, uploads it to a draft GitHub release and
# starts publish.yml, which signs and publishes it. Nothing is installed here.
# Before running: the version is raised in the file VERSION, release-notes.md is written, the
# download links in README.md are changed, all of it is merged into main, and this folder is on that commit without changes.
#   --build-only   stop after the package is built and checked
set -euo pipefail
cd "$(dirname "$0")/../.."
REPO="sstt3lla/bubble-zip"
VERSION="${1:-}"
NOTES="scripts/app/release-notes.md"
die() { echo "$*" >&2; exit 1; }
[[ "${VERSION}" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || die "usage: scripts/app/release.sh <version> [--build-only]"
grep -qxF "## What's new in ${VERSION}" "${NOTES}" || die "${NOTES} is not about ${VERSION}"
for f in "${NOTES}" README.md; do # the download links at the top
    for end in .pkg -x64.exe -arm64.exe; do
        grep -qF "/releases/download/v${VERSION}/Bubble-Zip-${VERSION}${end})" "${f}" || die "${f} has no link to Bubble-Zip-${VERSION}${end}"
    done
done
python3 - <<'PY' || die "contact.json has no bot: Help → Contact support would be empty"
import json, sys
c = json.load(open("app/Sources/BubbleZip/Resources/Support/contact.json"))
sys.exit(0 if c["telegramBot"] else 1)  # without an email its button is hidden
PY
[ "$(cat VERSION)" = "${VERSION}" ] || die "the file VERSION says $(cat VERSION), not ${VERSION}"

if [ "${2:-}" != "--build-only" ]; then
    git fetch -q origin main
    [ -z "$(git status --porcelain)" ] || die "there are uncommitted changes"
    [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || die "this folder is not on the latest main"
    git fetch -q origin "refs/tags/v${VERSION}:refs/tags/v${VERSION}" 2>/dev/null || true
    if git rev-parse -q --verify "refs/tags/v${VERSION}" >/dev/null; then # an existing tag must hold the same app
        git diff --quiet "v${VERSION}" HEAD -- app/Sources app/Package.swift scripts/app/pkg scripts/app/vendor.lock ||
            die "tag v${VERSION} points to other code"
    fi
    if STATE="$(gh release view "v${VERSION}" -R "${REPO}" --json isDraft -q .isDraft 2>/dev/null)"; then
        [ "${STATE}" = "true" ] || die "${VERSION} is already published"
    fi
fi

# The same SDK as in CI: a newer one changes how the windows look.
if [ -z "${SDKROOT:-}" ]; then
    SDKROOT="$({ ls -d "$(xcode-select -p)"/SDKs/MacOSX26.*.sdk \
        "$(xcode-select -p)"/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.*.sdk 2>/dev/null || true; } | sort -V | tail -1)"
    [ -n "${SDKROOT}" ] || die "no macOS 26 SDK here"
fi
export SDKROOT
echo "== SDK ${SDKROOT}"

echo "== tests (in parallel with the build)"
python3 scripts/app/l10n-keys.py
TEST_ARGS=()
CLT="/Library/Developer/CommandLineTools"
if [ "$(xcode-select -p)" = "${CLT}" ]; then # without Xcode the Testing library has to be pointed at
    F="${CLT}/Library/Developer/Frameworks"
    TEST_ARGS=(-Xswiftc "-F${F}" -Xswiftc -plugin-path -Xswiftc "${CLT}/usr/lib/swift/host/plugins/testing"
        -Xlinker -rpath -Xlinker "${F}" -Xlinker -rpath -Xlinker "${CLT}/Library/Developer/usr/lib")
fi
mkdir -p build
swift test --package-path app --scratch-path app/.build/release-tests ${TEST_ARGS[@]+"${TEST_ARGS[@]}"} > build/tests.log 2>&1 &
TESTS=$!

echo "== package"
BZ_UPDATE_REPO="${REPO}" BZ_LINKS_ACTIVE=true BZ_VERSION="${VERSION}" BZ_BUILD="$(git rev-list --count HEAD)" \
    scripts/app/build-pkg.sh --build
wait "${TESTS}" || { tail -40 build/tests.log >&2; die "the tests failed"; }
grep "Test run" build/tests.log
PKG="build/Bubble-Zip-${VERSION}.pkg"
CHECK="$(mktemp -d)"
trap 'rm -rf "${CHECK}"' EXIT
pkgutil --expand-full "${PKG}" "${CHECK}/x"
APP="${CHECK}/x/BubbleZip-component.pkg/Payload/Applications/Bubble Zip.app"
codesign --verify --deep --strict "${APP}"
for f in MacOS/BubbleZip MacOS/BubbleZipHelper MacOS/bubblezip-mcp Resources/sing-box Resources/xray; do
    for arch in arm64 x86_64; do
        lipo "${APP}/Contents/${f}" -verify_arch "${arch}" || die "${f} has no ${arch}"
    done
done
SHA="$(shasum -a 256 "${PKG}" | cut -d' ' -f1)"
echo "== ${PKG} ${SHA}"
[ "${2:-}" != "--build-only" ] || exit 0

echo "== tag and draft release"
# Only the owner may create version tags (a rule of the repository), so publish.yml cannot do it.
if ! git rev-parse -q --verify "refs/tags/v${VERSION}" >/dev/null; then
    git tag "v${VERSION}"
fi
git push -q origin "refs/tags/v${VERSION}"
gh release view "v${VERSION}" -R "${REPO}" >/dev/null 2>&1 ||
    gh release create "v${VERSION}" -R "${REPO}" --draft --target "$(git rev-parse HEAD)" \
        --title "Bubble Zip ${VERSION}" --notes-file "${NOTES}"
gh release upload "v${VERSION}" "${PKG}" -R "${REPO}" --clobber
gh workflow run publish.yml -R "${REPO}" --ref main -f "version=${VERSION}" -f "sha256=${SHA}"
echo "Approve the run when the Windows installers are built: https://github.com/${REPO}/actions/workflows/publish.yml"
