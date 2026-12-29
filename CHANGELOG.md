# Changelog

## 0.11.0

### Features

- **spec:** regenerate from FinaticAPI 685fb72d5c0c

## 0.10.0

### Features

- **spec:** regenerate from FinaticAPI 6de5e3eb6fa5

### Fixes

- **spec:** accept a null order leg quantity (#102)

## 0.9.0

### Features

- **spec:** regenerate from FinaticAPI 215568a28029
- **spec:** regenerate from FinaticAPI eb5941eb6a24

## 0.8.0

### Features

- **spec:** regenerate from FinaticAPI 83e5ca10f0e2

## 0.7.0

### Features

- **spec:** regenerate from FinaticAPI d3de7052fb65 (#76)

## 0.6.0

### Features

- **spec:** regenerate from FinaticAPI 0876fb6c55d9
- **spec:** regenerate from FinaticAPI 82fae9500460

### Other changes

- re-pin sdk-tooling to 2fbe51f (#70)

## 0.5.0

### Breaking changes

- **swift:** decimal JSONValue, order helper with Event Contract intent (COV15-04, COV15-23) (#54)
- **realtime:** run the client against the shared protocol simulator; earliestSequence is nullable (SDK-F5 / SDK-CL15) (#50)

### Features

- **spec:** regenerate from FinaticAPI 4c04e6b51d19 (#62)
- **spec:** regenerate from FinaticAPI 236160a5eae0 (#56)
- **spec:** regenerate from FinaticAPI 18aca0457a39
- **spec:** regenerate from FinaticAPI 8c5baeb53037
- **spec:** regenerate from FinaticAPI a48f378d79fa (#41)
- **spec:** regenerate from FinaticAPI 60f1d6f0f2dc (#39)
- **spec:** regenerate from FinaticAPI 8924fc98946d (#33)
- **spec:** regenerate from FinaticAPI 331e51abaa99 (#32)
- **spec:** regenerate from FinaticAPI ab8847b886e3 (#31)

### Fixes

- **realtime:** send ticket as first auth message, not in URL (OUT-20) (#49)
- **swift:** stalled pagination throws; Retry-After and URLError retry rules; no portal URL in errors (COV15-16/19/20/25) (#53)
- **models:** money and open-enum fields decode (no empty structs, no Double); regenerate from API develop (COV15-02/03/04/24) (#52)

### Other changes

- Sync main into develop before release (12-21) (#63)
- re-pin shared .github workflows to main d0e7a15 (#61)
- enforce 88% line coverage gate on hand-written layer (#60)
- move workflow regression test out of the product-test namespace (#59)
- **conformance:** shared pagination vectors (SDK-CL8) (#58)
- architecture overview, how we work, docs checklist (#57)
- **ci:** re-pin sdk-tooling to .github 6ba4153 (realtime conformance, gitleaks test-data allowlist) (#51)
- check the conformance vector copy in CI (conformance_dir) (#48)
- **conformance:** shared cross-SDK vectors + fixes (asset_types alias, error category/retryable) (#47)
- **tooling:** shared sdk-tooling, thin workflows, one release system (#46)
- the API contract is the one owner of this SDK's surface (#45)
- **spec:** fail curation if a broker-credential route or model survives
- **spec:** name analytics and holdings operations (#40)
- **spec-sync:** regenerate only when the FinaticAPI spec hash changed (#36)
- spec-sync starts CI, auto-merges and closes superseded regen PRs

### Notes

- **BREAKING (JSONValue, COV15-04):** `JSONValue.double(Double)` is replaced by `.decimal(Decimal)` (`isDecimal`, `decimalValue`, `init(_: Decimal)`, `init?(decimalString:)`); a JSON number is decoded straight to `Decimal`, so `12345678901234567.89` or `0.1000000000000000055511` in an untyped row or realtime event keeps every digit. The `ExpressibleByFloatLiteral` conformance is removed (a float literal is a binary `Double` before the SDK sees it). `JSONValue.swift` now comes from `templates/swift6/JSONValue.mustache`. Generated number fields were already `Decimal` (previous entry). Mark the next version as breaking.
- **Feature (decimals, COV15-04):** order amounts are written as exact JSON number literals (the order schema types them as numbers): a decimal `.string` under a decimal field name (the list is generated from the shared `decimal.json`, `scripts/gen_decimal_fields.py`) keeps its digits and goes out unquoted, nested legs included. `JSONValue.amount(_: Double)` / `amount(_: Float)` accept a native float for compatibility and write its shortest round-trip digits (`0.1` -> `0.1`, `1e-7` -> `0.0000001`, `5.0` -> `5`), throwing `FinaticError.invalidRequest` for NaN and infinity. Not breaking.
- **Feature (orders, COV15-23):** `Finatic.placeOrder` / `modifyOrder` / `cancelOrder` helpers (idempotency key required, broker hint) and `FinaticOrders.prepare`: a known `assetType` is sent in its lowercase wire value and an Event Contract order (`event_contract`, any case) without `positionEffect` `open` or `close` throws `FinaticError.invalidRequest` before any request (same rule as the Node SDK).
- **Chore:** sdk-tooling pinned to the merged FinaticORG/.github #49 sha `ca4c809` and the shared `decimal.json` vectors vendored.
- **Fix (models):** decimal and open-enum fields of orders, fills and positions (`quantity`, `price`, `commission`, `marketValue`, `costBasis`, `status`, `assetType`...) were generated as empty structs and lost their values or failed to decode. They are now `String` (a JSON number is read as its decimal text), and every other JSON number is `Decimal` instead of `Double`, so money never passes through binary float. Decimals are sent as plain JSON numbers (the generator default sent `"1,234.5"`).
- **BREAKING (models):** the empty union structs (`Quantity1`, `Price`, `Status`, `Assettype`, ...) are gone; their fields are `String`. Number fields are `Decimal` instead of `Double`.
- **Fix (orders):** no longer sends the deprecated `paperTradeConfirmed: false` on every order command.
- **Spec:** regenerated from FinaticAPI develop: removes `getAccountResource` and `Finatic.accountResource` (the API removed `GET /accounts/{accountId}/{resource}`). List `meta` is the typed `PageMeta`; `FinaticPage(rows:meta:)` accepts it.
- **Fix (pagination):** `paginate` and the list helpers throw `FinaticError.api` with code `PAGINATION_STALLED` when `has_more` is true but the next token is missing, empty or repeated (also A-B-A-B), or `next_offset` does not advance. They used to stop silently with a truncated list.
- **Fix (retry):** a `Retry-After` of `nan`, `inf` or `1e30` is ignored (backoff is used); only transient network errors (timeout, connection refused or lost, offline, DNS) are retried, not a bad URL or a TLS failure; a cancelled task surfaces as a transport error.
- **Fix (portal):** the invalid-portal-URL error no longer repeats the URL (it is a secret).
- **BREAKING (realtime):** `FinaticRealtimeResumeGap.earliestSequence` is now `Int?` (nil when the server holds no events): callers must unwrap it. Mark the next version as breaking.

## 0.4.1

### Fixes

- **sdk:** stop forcing X-Finatic-Environment live; read field from details.errors

## 0.4.0

### Features

- **sdk:** helper-layer parity (typed errors, env detection, generic paginate, realtime, idempotency guard)

## 0.3.0

### Features

- **spec:** regenerate from FinaticAPI 3c69819a995e

### Other changes

- remove CocoaPods publishing (#14)

## 0.2.0

### Features

- **spec:** regenerate from FinaticAPI 6e52f604

### Fixes

- **ci:** remove unconditional dependency auto-enable (#9)
- **ci:** stage release and spec-sync changes with plain git add -A

## 0.1.1

### Other changes

- license the SDK under Apache-2.0
- order payloads keep standard and provider fields; README trading section (#1)

### Notes

- Licensed under the Apache License, Version 2.0 (was a proprietary license
  that forbade publishing to package registries). Adds a NOTICE file.
- Test that `placeOrder` / `modifyOrder` send the standard order fields and
  provider-specific fields of the free-form `AccountOrderPayload` unchanged.
- README: trading section; a `Retry-After` over 60 s fails with `.api(429)`.

## 0.1.0

First release of the Swift mobile client SDK (iOS, macOS), at parity with the
browser Client SDK's session model.

### Features

- Generated client for the curated FinaticAPI client surface (24 operations:
  session start/portal/user, accounts, orders, fills, positions, balances,
  transactions, account grants, integrations) from FinaticORG/FinaticAPI@fd1d64a
  with openapi-generator 7.18.0. No API-key operation exists in the package.
- `Finatic` client: `startSession(oneTimeToken:userId:)` (reports
  `authenticated`, `status`, `providedUserIdRejected`,
  `portalConnectionManagementPending`), `useSession`, `clearSession`,
  `getSessionUser`, `getPortalURL` with `FinaticPortalOptions`, and
  `configuration` for calling generated operations with the session.
- Retries for idempotent requests (GET/HEAD/OPTIONS, writes with an
  `Idempotency-Key`) on 429/502/503/504 and transport errors, full-jitter
  backoff, `Retry-After` honored up to 60 s; `maxRetries` (default 3).
- `AsyncThrowingStream` pagination: `orders`, `positions`, `balances`,
  `transactions`, `accountResource` (page tokens) and `orderFills` (offsets).
- Typed `FinaticError`.
- `X-Finatic-SDK: finatic-client-swift/<version>` and a stable User-Agent on
  every request.
- Swift Package at the repository root; CocoaPods podspec `FinaticClient`.
