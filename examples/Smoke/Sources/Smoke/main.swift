import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import FinaticClient

let base = ProcessInfo.processInfo.environment["FINATIC_BASE_URL"] ?? "http://127.0.0.1:4010"
// In an app the one-time token comes from your backend (server SDK getToken).
let finatic = Finatic(baseURL: base, maxRetries: 0)
do {
    let session = try await finatic.startSession(oneTimeToken: "ott_from_backend")
    let portal = try await finatic.getPortalURL(FinaticPortalOptions(mode: "dark"))
    let accounts = try await AccountsAPI.listAccounts(apiConfiguration: finatic.configuration).success?.data ?? []
    guard session.sessionId == "sess_mock_123", portal.absoluteString.contains("mode=dark"), accounts.count == 2 else {
        print("SMOKE FAIL: unexpected values", session.sessionId, portal, accounts.count)
        exit(1)
    }
    print("SMOKE OK swift")
} catch {
    print("SMOKE FAIL:", error)
    exit(1)
}
