#!/bin/bash
# Runs one test target on GitHub. When the tests stand still, says where: prints the
# stacks of the test process and fails, instead of waiting for the job's time limit.
#   scripts/app/ci-tests.sh <test target>   (from app/, after swift build --build-tests)
set -euo pipefail
LIMIT="${BZ_TEST_LIMIT:-240}"
SDKROOT="$(xcrun --show-sdk-path)"; export SDKROOT
swift test --skip-build --filter "^$1\\." &
TESTS=$!
for ((i = 0; i < LIMIT; i++)); do
    kill -0 "${TESTS}" 2>/dev/null || { wait "${TESTS}"; exit; }
    sleep 1
done
echo "== the tests stand still after ${LIMIT} s"
ps -axo pid,ppid,etime,command | grep -E 'xctest|swiftpm|swift-test' | grep -v grep || true
for pid in $(pgrep -f 'swiftpm-testing-helper|xctest' || true); do
    echo "== stacks of ${pid}"; sample "${pid}" 2 -mayDie 2>/dev/null | head -150 || true
done
pkill -f 'swiftpm-testing-helper|xctest' || true
kill "${TESTS}" 2>/dev/null || true
exit 1
