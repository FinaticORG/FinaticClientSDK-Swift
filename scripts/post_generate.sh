#!/usr/bin/env bash
# Mechanical fixes to the generated core (run by scripts/generate.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
# paperTradeConfirmed is deprecated and ignored by the API; do not send its default (false) on every
# order command (Dart strips it the same way).
f=Sources/FinaticClient/Models/AccountOrderCommandRequest.swift
sed -i 's/paperTradeConfirmed: Bool? = false/paperTradeConfirmed: Bool? = nil/g' "$f"
grep -q 'paperTradeConfirmed: Bool? = false' "$f" && { echo "paperTradeConfirmed default not stripped" >&2; exit 1; }
exit 0
