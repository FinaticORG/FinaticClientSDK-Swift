#!/usr/bin/env bash
# Print the SDK version (source of truth: Sources/FinaticClient/Finatic/Version.swift).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
sed -n 's/^    public static let version = "\(.*\)"$/\1/p' "$ROOT/Sources/FinaticClient/Finatic/Version.swift"
