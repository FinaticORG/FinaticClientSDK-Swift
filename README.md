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

Requires Swift 6 and iOS 16 / macOS 13 / tvOS 16 / watchOS 9 or newer. No
third-party dependencies.

## Create a client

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

`Finatic(baseURL:environment:maxRetries:timeout:userAgent:urlSession:)` are all
optional. This SDK authenticates with a session, never a company API key.

## Sandbox vs live

`environment: .sandbox` selects Finatic synthetic data; broker paper/sim
accounts stay `.live`. With no `environment:` option no header is sent and the
API uses the environment of the session, which is set by the company API key
that created it (a sandbox key makes a sandbox session). One-time tokens are
opaque, so the SDK never guesses from them. `finatic.environment` is the option
you passed, or `nil`.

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

## Place an order (idempotency key)

`AccountOrderPayload` is free-form: besides `finaticInstrumentId` /
`instrumentId`, set the standard fields and any provider-specific field with
the subscript. Everything is sent as given.

```swift
var order = AccountOrderPayload(finaticInstrumentId: "finatic:equity:AAPL")
order["symbol"] = .string("AAPL")
order["assetType"] = .string("equity")
order["orderType"] = .string("limit")
order["action"] = .string("buy")
order["orderQty"] = .string("1")
order["timeInForce"] = .string("day")
order["price"] = .string("187.25")    // decimals: .string or JSONValue(decimalString:), never a Double

order["routing"] = .string("SMART")   // provider-specific, passed through

let idempotencyKey = Finatic.newIdempotencyKey()   // or your own order reference
let result = try await finatic.placeOrder(
    accountId: accountId, order: order, idempotencyKey: idempotencyKey, broker: "alpaca")
print(result.accepted, result.order.orderId)
```

`finatic.placeOrder` / `modifyOrder(accountId:orderId:changes:...)` /
`cancelOrder(accountId:orderId:...)` wrap the generated `AccountsAPI` calls: they
require an `idempotencyKey` (sent as `Idempotency-Key`; a blank key throws
`FinaticError.invalidRequest` before anything is sent), send a known `assetType`
as its lowercase wire value (`EQUITY` -> `equity`), and throw
`FinaticError.invalidRequest` before any request for an Event Contract order
(`assetType` `event_contract`) without `positionEffect` `open` or `close`.
`FinaticOrders.prepare(_:)` applies the same rules if you call the generated
`AccountsAPI.placeOrder(accountOrderCommandRequest:)` yourself.

**Decimals are `Decimal`, never `Double`.** Generated number fields are `Decimal`
(decimal and open-enum fields typed as unions are `String`); a number in an
untyped `JSONValue` is `.decimal(Decimal)`, and `JSONValue` has no float literal on
purpose. Write prices as `.string("187.25")` or `JSONValue(decimalString: "187.25")`,
never `0.1 + 0.2` through a `Double`. Amounts go out as exact JSON numbers (a decimal string under a decimal field
name is unquoted on the wire). A native float is accepted through `try JSONValue.amount(0.1)` and sent as its shortest
round-trip digits (`0.1`); `NaN`/infinity throw.

Fetch the
broker's accepted fields (camelCase, per account) with `AccountsAPI.getOrderSchemas` first.

## Connect portal options

`FinaticPortalOptions` sets `theme` / `customTheme`, `brokers`, `kind`
(`broker`/`exchange`), `assetClasses`, `capabilities`, `stage`
(`production`/`beta`/`alpha`), `email` and `mode` (`light`/`dark`), with the
same query encoding as every Finatic SDK. Treat the URL as a secret.

## Errors and retries

Every failure is a `FinaticError`. API failures are `.api`; read them through the
accessors rather than matching the payload:

```swift
do {
    _ = try await AccountsAPI.cancelOrder(accountId: id, orderId: oid, idempotencyKey: key,
                                          apiConfiguration: finatic.configuration)
} catch {
    let e = FinaticError.from(error)   // converts the generated ErrorResponse
    print(e.status as Any, e.code as Any, e.message, e.field as Any, e.traceId as Any, e.retryAfter as Any)
}
```

| Accessor | Meaning |
|----------|---------|
| `status`, `code`, `message` | HTTP status, API error code, human-readable message |
| `field` | Offending input (`error.field`, else `error.details.field`, else the first `error.fields[].path`, else the 422 `detail[].loc` joined by `.`) |
| `traceId`, `details`, `retryAfter` | Trace id to quote to support, raw `error.details`, `Retry-After` seconds |

Other cases: `.transport` (no response after retries), `.invalidResponse`,
`.sessionNotStarted`, `.invalidPortalURL`, `.invalidRequest` (rejected locally)
and `.realtime`. Non-JSON error bodies still arrive as `.api` with the status.

Requests are retried on 429/502/503/504 and transport errors: GET/HEAD/OPTIONS
always, writes only when they carry an `Idempotency-Key`; writes without one are
never retried. Backoff is exponential with full jitter (0.5 s base, 8 s cap) and
`Retry-After` (seconds or HTTP date) is honored up to 60 seconds; a longer
`Retry-After` stops retrying and the call fails with `.api(statusCode: 429, ...)`.
`Finatic(maxRetries:)` sets the retry count (default 3; `0` disables). The retry
layer sits in the HTTP transport, so every generated call gets it.

## Paginate

```swift
for try await order in finatic.orders(accountId: accountId) {
    print(order.orderId)
}
```

`orders`, `positions`, `balances` and `transactions` follow
`meta.next_page_token`; `orderFills` follows `meta.next_offset`. Streams stop on
a repeated token or non-advancing offset, and cancel the underlying request when
you break out of the loop.

For any other generated list call, use the generic helper. Hand it a closure that
fetches one page; new endpoints need no SDK change:

```swift
let rows = Finatic.paginate { (token: String?) in
    let r = try await AccountsAPI.listOrders(accountId: accountId, pageToken: token,
                                             apiConfiguration: finatic.configuration)
    try FinaticError.throwIfFailed(r.error, traceId: r.traceId)
    return FinaticPage(rows: r.success?.data ?? [], meta: r.success?.meta)
}
for try await order in rows { print(order.orderId) }
```

`Finatic.paginate(offset:)` does the same for `offset` paging.

## Verify a webhook

Webhooks are server-side: verify them with a Finatic server SDK. This client SDK
does not receive webhooks.

## Realtime (beta)

Live events over one WebSocket (`URLSessionWebSocketTask`, also on Linux). Start a
session first; the ticket route is session-scoped. Realtime is rolling out and may
not be enabled on every environment yet: use it for live screens, keep REST for the
first load and for recovery after `onResumeGap`.

```swift
let realtime = try finatic.realtime()
_ = await realtime.onResumeGap { _ in /* reload through REST */ }
_ = await realtime.onError { print($0) }
let subscription = await realtime.subscribe(events: ["order.filled"], accounts: nil) { message in
    print(message.sequence, message.event)
}
// later
subscription.unsubscribe()   // the socket closes with the last subscription
await realtime.close()
```

It fetches a fresh ticket on every connect, pings every 30 s (reconnecting after
two missed pongs), reconnects with full-jitter backoff (0.5 s base, 30 s cap),
resumes from the last sequence and drops duplicate events. `status` and
`onStatusChange` report `idle`, `connecting`, `open`, `reconnecting`, `closed`
and `error`. Pass `socketFactory:` to `finatic.realtime(socketFactory:)` to supply
your own `FinaticRealtimeSocket`.

## SDK identification

Each request sends `X-Finatic-SDK: finatic-client-swift/<version>` so Finatic
can tell which SDK versions are in use. It carries no user data.

## Package layout

| Path | Role |
|------|------|
| `Sources/FinaticClient/Finatic/` | Hand-written `Finatic` client, retries, pagination, realtime, portal URL, errors |
| `Sources/FinaticClient/{APIs,Models,Infrastructure}` | Generated from the FinaticAPI contract (openapi-generator 7.18.0, swift6 + `templates/`) |
| `spec/` | Pinned FinaticAPI artifact (+ sha256 provenance) and the curated client spec |
| `scripts/` | `generate.sh`, `tooling.sh` (shared sdk-tooling: curate, drift, pull, version, changelog) |

## Common commands

| Task | Command |
|------|---------|
| Test | `swift test` (or `scripts/swift.sh swift test` in Docker) |
| iOS build | `xcodebuild -scheme FinaticClient -destination 'generic/platform=iOS Simulator' build` |
| Regenerate | `scripts/generate.sh` (needs Docker) |
| Drift check | `scripts/tooling.sh check_drift` |
| Smoke vs mock | `mock/run.sh client && scripts/swift.sh -w examples/Smoke sh -c 'swift build && .build/debug/Smoke'` |

## Documentation

- Quick start: https://finatic.dev/docs/quick-start/quick-start
- Embed Connect: https://finatic.dev/docs/quick-start/account-grants
- API reference: https://finatic.dev/docs/api-reference
- Browser Client SDK: https://github.com/FinaticORG/FinaticClientSDK
- Server SDKs (token minting): Python https://github.com/FinaticORG/FinaticServerSDK-Python, Node https://github.com/FinaticORG/FinaticServerSDK-Node, Go https://github.com/FinaticORG/FinaticServerSDK-Go

Coverage: CI enforces at least 88% line coverage on the hand-written layer (`Sources/FinaticClient/Finatic`) via `scripts/coverage_gate.sh`; generated code is excluded.

## License

Licensed under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE).
The license covers this SDK only; use of the Finatic API and service is subject
to Finatic's terms of service.
