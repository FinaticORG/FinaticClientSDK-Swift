#!/usr/bin/env bash
# Run a command in the swift:6.0 container with the repo mounted under its own
# name (SwiftPM path-dependency identity is the directory name).
# Usage: scripts/swift.sh [-w subdir] <command...>
# `swift test` needs python3 (the realtime simulator tests spawn it): use scripts/swift-test.sh, which builds
# scripts/swift-test-image (swift:6.0 + python3) and runs this with SWIFT_IMAGE set.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; NAME="$(basename "$ROOT")"; SUB=""
if [ "${1:-}" = "-w" ]; then SUB="/$2"; shift 2; fi
CACHE="${SWIFT_CACHE:-$ROOT/build/swift-home}"; mkdir -p "$CACHE"
exec docker run --rm --network host -u "$(id -u):$(id -g)" -e HOME=/sc -e FINATIC_BASE_URL \
  -v "$CACHE:/sc" -v "$ROOT:/src/$NAME" -w "/src/$NAME$SUB" "${SWIFT_IMAGE:-swift:6.0}" "$@"
