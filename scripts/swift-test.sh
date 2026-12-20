#!/usr/bin/env bash
# `swift build && swift test` in a swift:6.0 container that also has python3 (the realtime simulator tests spawn
# realtime_sim.py). Usage: scripts/swift-test.sh [swift test args...]
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
docker build -q -t finatic-swift-test "$DIR/swift-test-image" >/dev/null
SWIFT_IMAGE=finatic-swift-test exec "$DIR/swift.sh" sh -c 'swift build && swift test "$@"' sh "$@"
