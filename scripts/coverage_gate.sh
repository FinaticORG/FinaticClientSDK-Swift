#!/usr/bin/env bash
# Coverage gate for the hand-written layer (Sources/FinaticClient/Finatic); generated APIs/Models/Infrastructure are
# excluded. Runs the unit tests with coverage in the swift test container, then checks line coverage.
# Usage: scripts/coverage_gate.sh [min-percent]
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
MIN="${1:-88}"
docker build -q -t finatic-swift-test "$DIR/swift-test-image" >/dev/null
SWIFT_IMAGE=finatic-swift-test "$DIR/swift.sh" sh -c 'swift build && swift test --enable-code-coverage >/dev/null && cp "$(swift test --show-codecov-path)" build/codecov.json'
python3 - "$MIN" "$DIR/../build/codecov.json" <<'PY'
import json, sys
want = float(sys.argv[1])
d = json.load(open(sys.argv[2]))
hit = tot = 0
for f in d["data"][0]["files"]:
    if "/Sources/FinaticClient/Finatic/" in f["filename"]:
        s = f["summary"]["lines"]; hit += s["covered"]; tot += s["count"]
pct = 100.0 * hit / tot
print(f"hand-written line coverage: {pct:.1f}% ({hit}/{tot}); gate {want}%")
sys.exit(0 if pct >= want else 1)
PY
