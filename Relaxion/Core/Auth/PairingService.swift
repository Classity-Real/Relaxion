import Foundation

/// Redeems an opencode pairing code.
///
/// The desktop/CLI side calls `POST /api/pair` to mint a short-lived code
/// and (per opencode's docs) shows it as a QR code pointing at
/// `GET /auth/connect/{code}` on the server's own base URL. Relaxion is the
/// *phone* side: it scans that URL, hits it with `Accept: application/json`
/// instead of following the browser redirect, and gets back a
/// `{ "token": "..." }` session token to store as the server password.
enum PairingService {
    struct ConnectResponse: Decodable {
        let token: String
    }

    /// Accepts either:
    /// - a full URL as encoded in the QR code, e.g.
    ///   `http://192.168.1.23:4096/auth/connect/ABCD1234`
    /// - a bare pairing code, if the user types it in by hand instead of
    ///   scanning, paired with a server address entered separately.
    static func redeem(scannedText: String, fallbackHost: URL?) async throws -> ServerConnection {
        let connectURL: URL
        let baseURL: URL

        if let parsed = URL(string: scannedText), parsed.scheme?.hasPrefix("http") == true {
            connectURL = parsed
            baseURL = URL(string: "\(parsed.scheme!)://\(parsed.host!)\(parsed.port.map { ":\($0)" } ?? "")")!
        } else if let host = fallbackHost {
            baseURL = host
            connectURL = host.appendingPathComponent("auth/connect/\(scannedText)")
        } else {
            throw PairingError.missingServerAddress
        }

        var request = URLRequest(url: connectURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw PairingError.rejected
        }
        let decoded = try JSONDecoder().decode(ConnectResponse.self, from: data)

        let label = baseURL.host ?? baseURL.absoluteString
        return ServerConnection(baseURL: baseURL, token: decoded.token, label: label)
    }

    enum PairingError: LocalizedError {
        case missingServerAddress
        case rejected

        var errorDescription: String? {
            switch self {
            case .missingServerAddress:
                return "Enter the server's address, or scan the QR code shown by `opencode` instead."
            case .rejected:
                return "That pairing code was rejected or has expired. Generate a new one with `opencode service start` and try again."
            }
        }
    }
}
