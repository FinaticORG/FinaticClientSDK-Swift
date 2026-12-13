#if canImport(SwiftUI) && canImport(AuthenticationServices)
import AuthenticationServices
import FinaticClient
import SwiftUI

/// Your backend mints the one-time token with the company API key (server SDK
/// `getToken`); the app never sees the key.
public protocol FinaticTokenProvider: Sendable {
    func oneTimeToken() async throws -> String
}

@MainActor
public final class ConnectModel: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published public var status = "Not connected"
    let finatic = Finatic(environment: .sandbox)
    let backend: FinaticTokenProvider
    private var authSession: ASWebAuthenticationSession?

    public init(backend: FinaticTokenProvider) { self.backend = backend }

    public func connect() async {
        do {
            try await finatic.startSession(oneTimeToken: try await backend.oneTimeToken())
            let url = try await finatic.getPortalURL(FinaticPortalOptions(mode: "dark"))
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "myapp") { [weak self] _, error in
                Task { @MainActor in self?.status = error == nil ? "Connected" : "Cancelled" }
            }
            session.presentationContextProvider = self
            authSession = session
            session.start()
        } catch {
            status = "Error: \(error)"
        }
    }

    /// After the user connects, list accounts and page through positions.
    public func loadPositions(accountId: UUID) async throws -> Int {
        var count = 0
        for try await _ in finatic.positions(accountId: accountId) { count += 1 }
        return count
    }

    public nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { ASPresentationAnchor() }
    }
}

public struct ConnectView: View {
    @StateObject private var model: ConnectModel

    public init(backend: FinaticTokenProvider) {
        _model = StateObject(wrappedValue: ConnectModel(backend: backend))
    }

    public var body: some View {
        VStack(spacing: 16) {
            Text(model.status)
            Button("Connect a broker") { Task { await model.connect() } }
        }
        .padding()
    }
}
#endif
