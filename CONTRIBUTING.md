# Contributing

Issue hygiene (templates, sizing, status flow) follows
[`.github/CONTRIBUTING.md`](.github/CONTRIBUTING.md). This file covers the code.

## Branches

Work on a feature branch, open a pull request into `develop`, then promote
`develop` to `main` with a pull request. Releases are cut from `main`.
Use conventional commit subjects (`feat:`, `fix:`, `docs:`, `chore:`); the
release changelog is written from them.

## Generated vs hand-written code

Files listed in `.openapi-generator/FILES` are generated; never edit them by
hand (generator template overrides live in `templates/swift6`). Everything in
`Sources/FinaticClient/Finatic/`, `Tests/`, `examples/`, `Package.swift` and
`FinaticClient.podspec` is hand-written.

```bash
scripts/generate.sh      # curate spec/finaticapi-v1.json (client profile) and regenerate (Docker)
scripts/check_drift.sh   # CI gate: the committed tree equals a fresh generation
swift test               # or: scripts/swift.sh swift test
mock/run.sh client && scripts/swift.sh -w examples/Smoke sh -c 'swift build && .build/debug/Smoke'
```

`scripts/curate_spec.py` keeps only operations marked for SDKs, drops internal,
portal, owner and MCP routes, and for this client profile also drops every
operation that needs the company API key plus webhooks and user offboarding. It
fails if an API-key or MCP surface survives, and a new FinaticAPI operation
fails curation until it gets a `METHOD_NAMES` entry.

## Spec updates

`.github/workflows/spec-sync.yml` pins the newest FinaticAPI artifact,
regenerates, tests, and opens a `bot/spec-sync` pull request against
`develop`. It runs nightly and on a `repository_dispatch` event of type
`finatic-api-spec-updated` (optional `client_payload.sha`). It needs the
`FINATIC_API_SPEC_TOKEN` secret (contents:read on FinaticORG/FinaticAPI).

## Releases

Tags are plain semver (`0.2.0`, no `v`), which is what SwiftPM resolves.

1. Run the **Prepare release** workflow with the version. It opens
   `chore(release): X.Y.Z` against `main` (Version.swift, podspec, CHANGELOG).
2. Merge it, then tag the merge commit: `git tag X.Y.Z <sha> && git push origin X.Y.Z`.
3. `release.yml` verifies the tag matches `Version.swift` and the podspec, runs
   the tests, creates the GitHub release from the CHANGELOG entry (SwiftPM
   consumes the tag), pushes the podspec to CocoaPods trunk when
   `COCOAPODS_TRUNK_TOKEN` is set, and opens a version-sync PR to `develop`.
