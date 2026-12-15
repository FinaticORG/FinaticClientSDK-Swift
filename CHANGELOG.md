# Changelog

## Unreleased

### Breaking changes

- `FinaticError.api` now carries three more associated values (`field`, `details`, `retryAfter`, all defaulted) and `FinaticError` has two more cases (`invalidRequest`, `realtime`). Code that pattern-matches `.api(statusCode:code:message:traceId:)` with exactly four bindings, or switches over `FinaticError` without a default, must be updated; the `status`, `code`, `message`, `field`, `traceId`, `details` and `retryAfter` accessors work for every case. This shipped in 0.4.0.

### Fixes

- The SDK no longer sends `X-Finatic-Environment: live` when no `environment:` is given, and no longer guesses sandbox from the one-time token (tokens are opaque). Without the option no header is sent and the API uses the environment of the session, so a sandbox session stays sandbox. `Finatic.environment` is now optional.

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
