#!/bin/bash
# Launches the app in the sandbox with a scenario and captures it.
#   scripts/app/snapshot.sh <out.png> <scenario> [extra app args…]
# BZ_SNAP_TARGET: main (window), sheet (window area with its sheet),
#                 setup (Setup Assistant), menu (menu bar menu).
# BZ_SNAP_WAIT: seconds before the capture. BZ_SNAP_FRAMES: extra frames
#   (out-1.png, out-2.png…) taken every BZ_SNAP_STEP seconds, for animations.
# Nothing on the Mac is changed: the sandbox simulates the service, the wall,
# DNS and the network, and keeps its data in its own temporary folder.
set -euo pipefail
OUT="$1"; SCEN="$2"; shift 2
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="${ROOT}/build/Bubble Zip.app/Contents/MacOS/BubbleZip"
WORK="$(mktemp -d /tmp/bz-snap.XXXXXX)"
TARGET="${BZ_SNAP_TARGET:-main}"
"${APP}" --sandbox-dir "${WORK}/sandbox" --scenario "${SCEN}" --window-info "${WORK}/windows.txt" "$@" >/dev/null 2>&1 &
PID=$!
for _ in $(seq 1 40); do [ -s "${WORK}/windows.txt" ] && break; sleep 0.25; done
sleep "${BZ_SNAP_WAIT:-2.5}"
LIST="$(swift -e "
import CoreGraphics
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in l where (w[kCGWindowOwnerPID as String] as? Int32) == ${PID} {
  let b = w[kCGWindowBounds as String] as! [String: Double]
  print(w[kCGWindowNumber as String] as! Int, w[kCGWindowLayer as String] as! Int, Int(b[\"X\"]!), Int(b[\"Y\"]!), Int(b[\"Width\"]!), Int(b[\"Height\"]!), (w[kCGWindowName as String] as? String ?? \"-\").replacingOccurrences(of: \" \", with: \"_\"))
}" 2>/dev/null)"
pick() { echo "${LIST}" | awk -v want="$1" '
  want=="setup" && $2==0 && $7 ~ /Setup/ {print; exit}
  want=="main" && $2==0 && $7 !~ /Setup/ && $5>=530 {print; exit}
  want=="menu" && $2>0 && $5>100 && $6>60 {print; exit}'; }
shoot() {
  local out="$1" L
  case "${TARGET}" in
    setup) L="$(pick setup)"; screencapture -x -o -l "$(echo "$L" | awk '{print $1}')" "${out}" ;;
    menu)  L="$(pick menu)"; read -r _ _ X Y W H _ <<< "$L"; screencapture -x -R "$((X - 160)),$((Y - 30)),$((W + 180)),$((H + 40))" "${out}" ;;
    sheet) L="$(pick main)"; read -r _ _ X Y W H _ <<< "$L"; screencapture -x -R "${X},${Y},${W},${H}" "${out}" ;;
    *)     L="$(pick main)"; screencapture -x -o -l "$(echo "$L" | awk '{print $1}')" "${out}" ;;
  esac
}
shoot "${OUT}" || true
for ((i = 1; i <= ${BZ_SNAP_FRAMES:-0}; i++)); do sleep "${BZ_SNAP_STEP:-0.15}"; shoot "${OUT%.png}-${i}.png" || true; done
if [ -f "${OUT}" ]; then echo "ok ${OUT##*/}"; else echo "FAILED ${OUT##*/}: ${LIST}"; fi
kill "${PID}" 2>/dev/null || true
wait "${PID}" 2>/dev/null || true
rm -rf "${WORK:?}"
