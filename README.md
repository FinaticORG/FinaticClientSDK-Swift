# Finatic Client SDK (Swift)

Swift SDK for embedding Finatic in **iOS and macOS apps**. The app holds a
Finatic *session*, never the company API key: your backend mints a 90-second
one-time token with a Finatic server SDK and hands it to the app.

## Install

Swift Package Manager (Xcode: File > Add Package Dependencies):

```swift
.package(url: "https://github.com/FinaticORG/FinaticClientSDK-Swift.git", from: "0.1.0")
// target dependency: .product(name: "FinaticClient", package: "FinaticClientSDK-Swift")
```

CocoaPods (once published to trunk): `pod 'FinaticClient', '~> 0.1'`.

Requires Swift 6 and iOS 16 / macOS 13 / tvOS 16 / watchOS 9 or newer. No
third-party dependencies.

## Quick start

```swift
import FinaticClient

let finatic = Finatic(environment: .sandbox)

// 1. Your backend: server SDK getToken() -> 90-second one-time token.
let token = try await myBackend.finaticOneTimeToken()

// 2. Start a session and open Connect.
try await finatic.startSession(oneTimeToken: token)
let url = try await finatic.getPortalURL(FinaticPortalOptions(mode: "dark"))
// Open url in ASWebAuthenticationSession or SFSafariViewController.

// 3. After the user connects (Connect onSuccess / account.grant.created on your
//    backend), start an authenticated session for that portal user and read.
let session = try await finatic.startSession(oneTimeToken: try await myBackend.finaticOneTimeToken(),
                                             userId: portalUserId)
guard session.authenticated else { return }
let accounts = try await AccountsAPI.listAccounts(apiConfiguration: finatic.configuration)
for try await position in finatic.positions(accountId: accountId) {
    print(position.securityId, position.quantity)
}
```

A SwiftUI version with `ASWebAuthenticationSession` is in
[`examples/Quickstart`](examples/Quickstart/Sources/Quickstart/ConnectView.swift)
(CI builds it for the iOS Simulator). [`examples/Smoke`](examples/Smoke) runs
against the mock API.

`environment: .sandbox` selects Finatic synthetic data. Broker paper/sim
accounts stay `.live`.

## Auth model

| Credential | Where it lives | Used for |
|------------|----------------|----------|
| Company API key | Your backend only (never in the app) | Minting one-time tokens |
| One-time token | Backend to app, 90-second TTL, single use | `startSession(oneTimeToken:userId:)` |
| Session id (`x-session-id`) | The app; persist it in the Keychain | Account reads, orders, Connect URL |

This SDK is generated from the *client* profile of the FinaticAPI contract:
every operation that needs the API key (session init, company sessions,
webhooks, user offboarding) is removed, so there is no way to put a key in the
binary. Resume a stored session with `useSession(_:)`; `clearSession()` signs
out.

Sessions are device-bound (User-Agent, Accept-Language). The SDK sends a fixed
User-Agent (`finatic-client-swift/<version> (<platform>)`); if you pass your
own `userAgent:`, keep it stable for the life of the session.

`startSession` reports `authenticated` separately from success: account reads
need an `active` session carrying the server-authoritative user id. The result
also exposes `status`, `providedUserIdRejected` and
`portalConnectionManagementPending`.

All generated operations are available (`AccountsAPI`, `AccountGrantsAPI`,
`SessionAPI`, `IntegrationsAPI`); pass `apiConfiguration: finatic.configuration`
so they carry the session, SDK header and retry policy. Order commands take an
`idempotencyKey`, which also makes them safe to retry.

## Trading

`AccountOrderPayload` is free-form: besides `finaticInstrumentId` /
`instrumentId`, set the standard fields and any provider-specific field with
the subscript. Everything is sent as given.

```swift
var order = AccountOrderPayload(finaticInstrumentId: "finatic:equity:AAPL")
order["symbol"] = .string("AAPL")
order["orderType"] = .string("limit")
order["quantity"] = .string("1")
order["side"] = .string("buy")
order["limitPrice"] = .double(187.25)
order["routing"] = .string("SMART")   // provider-specific, passed through

let result = try await AccountsAPI.placeOrder(
    accountId: accountId,
    idempotencyKey: "partner-order-123",
    accountOrderCommandRequest: AccountOrderCommandRequest(order: order),
    apiConfiguration: finatic.configuration)
```

`modifyOrder` takes the same request; `cancelOrder` takes the order id. All
three require an `idempotencyKey`, so they are retried safely. Fetch the
broker's accepted fields with `AccountsAPI.getOrderSchemas` first.

## Connect portal options

`FinaticPortalOptions` sets `theme` / `customTheme`, `brokers`, `kind`
(`broker`/`exchange`), `assetClasses`, `capabilities`, `stage`
(`production`/`beta`/`alpha`), `email` and `mode` (`light`/`dark`), with the
same query encoding as every Finatic SDK. Treat the URL as a secret.

## Errors and retries

The `Finatic` helpers throw `FinaticError`:

| Case | Meaning |
|------|---------|
| `.api(statusCode:code:message:traceId:)` | Error envelope or non-2xx status |
| `.transport(message:)` | No response (offline, DNS, timeout) after retries |
| `.invalidResponse` | Response missing required data |
| `.sessionNotStarted` | Call `startSession` first |
| `.invalidPortalURL` | API returned a non-absolute portal URL |

Generated calls throw the generated `ErrorResponse`; `FinaticError.from(error)`
converts it.

Requests are retried on 429/502/503/504 and transport errors: GET/HEAD/OPTIONS
always, writes only when they carry an `Idempotency-Key`; writes without one are
never retried. Backoff is exponential with full jitter (0.5 s base, 8 s cap) and
`Retry-After` is honored up to 60 seconds; a longer `Retry-After` stops
retrying and the call fails with `.api(statusCode: 429, ...)`. `Finatic(maxRetries:)` sets the retry count (default 3; `0` disables).

## Pagination

```swift
for try await order in finatic.orders(accountId: accountId) {
    print(order.orderId)
}
```

`orders`, `positions`, `balances`, `transactions` and `accountResource` follow
`meta.next_page_token`; `orderFills` follows `meta.next_offset`. Streams stop on
a repeated token or non-advancing offset, and cancel the underlying request when
you break out of the loop.

## SDK identification

Each request sends `X-Finatic-SDK: finatic-client-swift/<version>` so Finatic
can tell which SDK versions are in use. It carries no user data.

## Package layout

| Path | Role |
|------|------|
| `Sources/FinaticClient/Finatic/` | Hand-written `Finatic` client, retries, pagination, portal URL, errors |
| `Sources/FinaticClient/{APIs,Models,Infrastructure}` | Generated from the FinaticAPI contract (openapi-generator 7.18.0, swift6 + `templates/`) |
| `spec/` | Pinned FinaticAPI artifact (+ sha256 provenance) and the curated client spec |
| `scripts/` | `generate.sh`, `check_drift.sh`, `pull_spec.sh`, release helpers |

## Common commands

| Task | Command |
|------|---------|
| Test | `swift test` (or `scripts/swift.sh swift test` in Docker) |
| iOS build | `xcodebuild -scheme FinaticClient -destination 'generic/platform=iOS Simulator' build` |
| Regenerate | `scripts/generate.sh` (needs Docker) |
| Drift check | `scripts/check_drift.sh` |
| Smoke vs mock | `mock/run.sh client && scripts/swift.sh -w examples/Smoke sh -c 'swift build && .build/debug/Smoke'` |

## Documentation

- Quick start: https://finatic.dev/docs/quick-start/quick-start
- Embed Connect: https://finatic.dev/docs/quick-start/account-grants
- API reference: https://finatic.dev/docs/api-reference
- Browser Client SDK: https://github.com/FinaticORG/FinaticClientSDK
- Server SDKs (token minting): Python https://github.com/FinaticORG/FinaticServerSDK-Python, Node https://github.com/FinaticORG/FinaticServerSDK-Node, Go https://github.com/FinaticORG/FinaticServerSDK-Go

## License

Licensed under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE).
The license covers this SDK only; use of the Finatic API and service is subject
to Finatic's terms of service.
