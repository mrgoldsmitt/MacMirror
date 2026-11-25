import Foundation
import WebRTC

/// Response model from `https://stun-turn-rest-api.displaynote.com/stunturn-api/rest/credentials`
/// matching `phoenix::stunturn::StunTurnModel`.
public struct StunTurnCredentials: Codable, Equatable, Sendable {
    public let username: String
    public let password: String
    public let ttl: Int
    public let uris: [String]

    public init(username: String, password: String, ttl: Int, uris: [String]) {
        self.username = username
        self.password = password
        self.ttl = ttl
        self.uris = uris
    }
}

/// Fetches live STUN/TURN ICE credentials from DisplayNote's REST API using HMAC-SHA1 request signing
/// reconstructed from `phoenix::stunturn::StunTurnManager::fetchStunTurnServers()`.
public enum StunTurnClient {
    private static let logger = FileLogger.shared

    public static func fetchCredentials(config: SMARTBackendConfig) async -> StunTurnCredentials? {
        let base = config.stunTurnHost.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/stunturn-api/rest/credentials") else {
            logger.log(.error, category: "StunTurn", "Ungültige stunTurnHost URL: \(config.stunTurnHost)")
            return nil
        }

        let rnd = UUID().uuidString.lowercased()
        let signature = CryptoService.hmacSHA1Base64(message: rnd, key: config.stunTurnSharedKey)

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(rnd, forHTTPHeaderField: "x-stunturn-rnd")
        request.setValue(signature, forHTTPHeaderField: "x-stunturn-rnd-sig")
        request.setValue("montage", forHTTPHeaderField: "x-stunturn-client-category")
        request.setValue(config.release.lowercased(), forHTTPHeaderField: "x-stunturn-client-flavour")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                logger.log(.warn, category: "StunTurn", "Keine HTTP-Antwort erhalten")
                return nil
            }
            guard (200..<300).contains(http.statusCode) else {
                let body = String(data: data, encoding: .utf8) ?? ""
                logger.log(.warn, category: "StunTurn", "HTTP \(http.statusCode): \(body)")
                return nil
            }
            let decoded = try JSONDecoder().decode(StunTurnCredentials.self, from: data)
            logger.log(.info, category: "StunTurn", "Credentials geladen: \(decoded.uris.count) URIs (TTL \(decoded.ttl)s)")
            return decoded
        } catch {
            logger.log(.warn, category: "StunTurn", "Fehler beim Laden der STUN/TURN-Credentials: \(error.localizedDescription)")
            return nil
        }
    }

    public static func buildRTCIceServers(
        from credentials: StunTurnCredentials?,
        fallbackStunURL: String = "stun:stun.l.google.com:19302"
    ) -> [RTCIceServer] {
        var servers: [RTCIceServer] = []
        if let creds = credentials, !creds.uris.isEmpty {
            let stunURIs = creds.uris.filter { $0.lowercased().hasPrefix("stun:") }
            let turnURIs = creds.uris.filter { !$0.lowercased().hasPrefix("stun:") }
            if !stunURIs.isEmpty {
                servers.append(RTCIceServer(urlStrings: stunURIs))
            }
            if !turnURIs.isEmpty {
                servers.append(
                    RTCIceServer(
                        urlStrings: turnURIs,
                        username: creds.username,
                        credential: creds.password,
                        tlsCertPolicy: .insecureNoCheck
                    )
                )
            }
        }
        if !fallbackStunURL.isEmpty {
            servers.append(RTCIceServer(urlStrings: [fallbackStunURL]))
        }
        return servers
    }
}
