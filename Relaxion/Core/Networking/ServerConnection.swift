import Combine
import Foundation

/// A remembered opencode server: its base URL plus the pairing token used
/// as the request password. Persisted in the Keychain, never in
/// UserDefaults, since the token is a live credential for the user's
/// machine.
struct ServerConnection: Codable, Equatable {
    var baseURL: URL
    var token: String
    /// Friendly label shown in Settings, e.g. the hostname opencode reported
    /// in `GET /api/info`.
    var label: String
}

/// Holds the current connection (if any) and exposes it reactively to
/// SwiftUI. Reading/writing goes through `KeychainStore` so the token never
/// touches disk unencrypted.
@MainActor
final class ConnectionStore: ObservableObject {
    @Published private(set) var connection: ServerConnection?

    private let keychain = KeychainStore()
    private let key = "relaxion.server-connection"

    var isConnected: Bool { connection != nil }

    init() {
        connection = keychain.read(ServerConnection.self, forKey: key)
    }

    func save(_ connection: ServerConnection) {
        self.connection = connection
        keychain.write(connection, forKey: key)
    }

    func clear() {
        connection = nil
        keychain.delete(forKey: key)
    }
}
