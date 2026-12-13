#!/usr/bin/env bash
# Set the SDK version everywhere it appears, then regenerate (needs docker).
# Usage: scripts/set_version.sh 0.2.0
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
V="${1:?usage: set_version.sh X.Y.Z}"
[[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "not semver: $V" >&2; exit 1; }
sed -i "s/^    public static let version = \".*\"$/    public static let version = \"$V\"/" Sources/FinaticClient/Finatic/Version.swift
sed -i "s/^  s.version = '.*'$/  s.version = '$V'/" FinaticClient.podspec
sed -i "s/^  podVersion: .*/  podVersion: $V/" config/openapi-generator.yaml
scripts/generate.sh >/dev/null
echo "version set to $V"
