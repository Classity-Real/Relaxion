import Combine
import Foundation

/// Root object shared through the SwiftUI environment. Owns the persisted
/// server connection and hands out an `OpenCodeService` built from it;
/// views below `RootView` read `environment.connection` and
/// `environment.service` rather than constructing clients themselves.
@MainActor
final class AppEnvironment: ObservableObject {
    let connection: ConnectionStore
    private var cancellable: AnyCancellable?

    init() {
        connection = ConnectionStore()
        // `connection` is itself an ObservableObject (so `ConnectionStore`
        // can also be constructed and tested on its own), but views only
        // hold `@EnvironmentObject var environment: AppEnvironment` — so
        // its changes need forwarding onto AppEnvironment's own
        // `objectWillChange` or `RootView` would never notice a
        // completed pairing.
        cancellable = connection.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    /// `nil` until paired. Views that need it are only ever shown once
    /// `connection.isConnected` is true (see `RootView`), so force-building
    /// it there is safe.
    var service: OpenCodeService? {
        guard let active = connection.connection else { return nil }
        return OpenCodeService(connection: active)
    }

    func completePairing(_ pairedConnection: ServerConnection) {
        connection.save(pairedConnection)
    }

    func disconnect() {
        connection.clear()
    }
}
