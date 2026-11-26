import Foundation
import CoreVideo
import WebRTC

/// Models an attendee / participant in a SMART Mirror session (`AttendeeItem` in `SMARTMirrorApp`).
public struct SessionParticipant: Identifiable, Equatable, Codable {
    public let id: String
    public var name: String
    public var isLocalUser: Bool
    public var isTeacherOrModerator: Bool
    public var isPresenting: Bool
    public var isInGridView: Bool
    public var isAwaitingApproval: Bool
    public var isInLobby: Bool
    public var devicePlatform: String

    public init(
        id: String = UUID().uuidString,
        name: String,
        isLocalUser: Bool = false,
        isTeacherOrModerator: Bool = false,
        isPresenting: Bool = false,
        isInGridView: Bool = false,
        isAwaitingApproval: Bool = false,
        isInLobby: Bool = false,
        devicePlatform: String = "macOS (Native arm64)"
    ) {
        self.id = id
        self.name = name
        self.isLocalUser = isLocalUser
        self.isTeacherOrModerator = isTeacherOrModerator
        self.isPresenting = isPresenting
        self.isInGridView = isInGridView
        self.isAwaitingApproval = isAwaitingApproval
        self.isInLobby = isInLobby
        self.devicePlatform = devicePlatform
    }
}

/// Models a shared item (`Media` in `SharedItemsPanel.qml`), including the fix for the `Media.TypeZip` bug
/// discovered on line 306 of `SharedItemsPanel.qml` (`mediaDownloaded.type === Media.Type` -> `Media.TypeZip`).
public struct SharedMediaItem: Identifiable, Equatable, Codable {
    public enum MediaType: String, Codable, CaseIterable {
        case video = "Video"
        case link = "Web-Link"
        case document = "Dokument"
        case pdf = "PDF-Datei"
        case image = "Bild"
        case audio = "Audiodatei"
        case text = "Textdatei"
        /// Fixed bug from `SharedItemsPanel.qml:306` (`Media.Type` typo instead of `Media.TypeZip`)
        case zip = "ZIP-Archiv"

        public var categoryTab: CategoryTab {
            switch self {
            case .video: return .videos
            case .link: return .links
            case .document, .pdf, .image, .audio, .text, .zip: return .other
            }
        }

        public var systemIconName: String {
            switch self {
            case .video: return "film.fill"
            case .link: return "globe"
            case .document: return "doc.richtext.fill"
            case .pdf: return "doc.text.fill"
            case .image: return "photo.fill"
            case .audio: return "waveform"
            case .text: return "doc.plaintext.fill"
            case .zip: return "doc.zipper"
            }
        }

        public static func infer(from url: URL) -> MediaType {
            let ext = url.pathExtension.lowercased()
            switch ext {
            case "mp4", "mov", "m4v", "webm", "avi", "mkv": return .video
            case "pdf": return .pdf
            case "png", "jpg", "jpeg", "gif", "heic", "svg", "webp": return .image
            case "mp3", "wav", "m4a", "aac", "flac": return .audio
            case "txt", "md", "csv", "json", "xml": return .text
            case "zip", "tar", "gz", "7z", "rar": return .zip
            default: return .document
            }
        }
    }

    public enum CategoryTab: String, CaseIterable, Identifiable {
        case videos = "Videos"
        case links = "Links"
        case other = "Andere Dateien"

        public var id: String { rawValue }
    }

    public let id: String
    public var title: String
    public var subtitleOrURL: String
    public var mediaType: MediaType
    public var fileSizeBytes: Int64
    public var senderName: String
    public var timestamp: Date
    public var isBeingPresented: Bool
    public var localFileURL: URL?

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitleOrURL: String,
        mediaType: MediaType,
        fileSizeBytes: Int64 = 0,
        senderName: String,
        timestamp: Date = Date(),
        isBeingPresented: Bool = false,
        localFileURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitleOrURL = subtitleOrURL
        self.mediaType = mediaType
        self.fileSizeBytes = fileSizeBytes
        self.senderName = senderName
        self.timestamp = timestamp
        self.isBeingPresented = isBeingPresented
        self.localFileURL = localFileURL
    }

    public var formattedSize: String {
        guard fileSizeBytes > 0 else { return "Web-Link" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: fileSizeBytes)
    }
}

/// Real-time WebRTC & stream telemetry (`SessionStatsPanel.qml`).
public struct StreamTelemetryStats: Equatable {
    public var resolution: String = "1920×1080"
    public var fps: Int = 60
    public var bitrateKbps: Int = 4044
    public var codec: String = "H.264 (VideoToolbox Hardware via WebRTC M158)"
    public var rttMs: Int = 4
    public var packetLossPercent: Double = 0.0
    public var transportProtocol: String = "WSS TLS (Binary JSON) + WebRTC DTLS-SRTP"
    public var audioState: String = "ScreenCaptureKit 48 kHz Stereo"

    public init() {}
}

/// Complete DisplayNote Montage / SMART Mirror Signaling + WebRTC Coordinator:
/// 1. 10-digit Meeting IDs -> direct `wss://<ip>:8443` via `LocalWebSocketClient` (Binary JSON frames).
/// 2. 6–8 digit Meeting IDs / Room Names -> real RFC 6120 XMPP STARTTLS + SASL PLAIN on `xmpp.displaynote.com:443`,
///    `RequestReceiverJidIq`, local `wss://<service_host>:<service_port>` connection attempts, or XMPP `<montage-signaling>` fallback.
/// 3. `DEMO` / `000000` -> explicit local Mac loopback simulator for offline testing.
/// 4. Real WebRTC (`WebRTCManager`) call setup (`active-display-change`, `call-up`, `accept-call`, `negotiating` SDP/ICE, `track-uuid`, `hang-up`).
@MainActor
public final class SignalingClient: NSObject, ObservableObject {

    public enum ConnectionPhase: Equatable {
        case disconnected
        case resolvingMeetingID(String)
        case checkingBroadcastREST(String)
        case connectingDirectWSS(host: String, port: UInt16)
        case connectingCloudXMPP(host: String, node: String)
        case connected(routeDescription: String, isSimulatedReceiver: Bool)
        case error(String)
    }

    private enum ActiveTransport {
        case none
        case simulated
        case websocket
        case xmpp(receiverJID: String)

        var descriptionText: String {
            switch self {
            case .none: return "Nicht verbunden"
            case .simulated: return "Lokaler Loopback-Simulator"
            case .websocket: return "WSS TLS (Binary JSON) + WebRTC DTLS-SRTP"
            case .xmpp(let jid): return "XMPP STARTTLS Tunnel (\(jid)) + WebRTC"
            }
        }
    }

    @Published public private(set) var phase: ConnectionPhase = .disconnected
    @Published public private(set) var activeSessionID: String = ""
    @Published public private(set) var connectedReceiverName: String = ""
    @Published public private(set) var participants: [SessionParticipant] = []
    @Published public var sharedItems: [SharedMediaItem] = []
    @Published public var isGridViewEnabled: Bool = false
    @Published public var isModeratorModeEnabled: Bool = false
    @Published public var isLocalTeacher: Bool = false
    @Published public var isRemoteControlActive: Bool = false
    @Published public var telemetry = StreamTelemetryStats()
    @Published public private(set) var protocolLog: [String] = []
    @Published public private(set) var webRTCConnectionState: String = "Bereit"
    @Published public private(set) var activeDisplayAllowed: Bool = true

    public var onRemoteStartShareRequested: (@MainActor () async -> Void)?
    public var onRemoteStopShareRequested: (@MainActor () async -> Void)?

    private let logger = FileLogger.shared
    private let webRTCManager = WebRTCManager()
    private var xmppClient: XMPPClient?
    private var localWSClient: LocalWebSocketClient?
    private var activeTransport: ActiveTransport = .none

    private var clientUID: String = "{\(UUID().uuidString.lowercased())}"
    private var activeConfig: SMARTBackendConfig = SMARTBackendConfig()
    private var activeSettings: UserSettings = UserSettings()
    private var currentAttendeeName: String = "Mac"
    private var currentConnectAsTeacher: Bool = false

    // Handshake awaiters
    private var localSubscriptionContinuation: CheckedContinuation<[String: Any], Error>?
    private var montageConnectedContinuation: CheckedContinuation<[String: Any], Error>?

    public override init() {
        super.init()
        setupWebRTCCallbacks()
    }

    public func log(_ entry: String, level: FileLogger.Level = .info, category: String = "Signaling") {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(formatter.string(from: Date()))] \(entry)"
        protocolLog.append(line)
        if protocolLog.count > 250 {
            protocolLog.removeFirst(protocolLog.count - 250)
        }
        logger.log(level, category: category, entry)
    }

    /// Directly feeds captured `CVPixelBuffer` frames from `ScreenCaptureService` to `WebRTCManager` on the video queue.
    nonisolated public func pushCapturedVideoFrame(pixelBuffer: CVPixelBuffer, timestampNs: Int64) {
        webRTCManager.pushVideoFrame(pixelBuffer: pixelBuffer, timestampNs: timestampNs)
    }

    private func setupWebRTCCallbacks() {
        webRTCManager.onSendCallUp = { [weak self] callId in
            Task { @MainActor in
                guard let self else { return }
                let msg: [String: Any] = [
                    "subject": "call-up",
                    "callId": callId,
                    "source": self.clientUID,
                    "dest": "admin-receiver",
                    "from": self.clientUID,
                    "to": "admin-receiver"
                ]
                await self.sendProtocolJSON(msg)
            }
        }

        webRTCManager.onSendAcceptCall = { [weak self] callId in
            Task { @MainActor in
                guard let self else { return }
                let msg: [String: Any] = [
                    "subject": "accept-call",
                    "callId": callId,
                    "source": self.clientUID,
                    "dest": "admin-receiver",
                    "from": self.clientUID,
                    "to": "admin-receiver"
                ]
                await self.sendProtocolJSON(msg)
            }
        }

        webRTCManager.onSendHangUp = { [weak self] callId in
            Task { @MainActor in
                guard let self else { return }
                let msg: [String: Any] = [
                    "subject": "hang-up",
                    "callId": callId,
                    "source": self.clientUID,
                    "dest": "admin-receiver",
                    "from": self.clientUID,
                    "to": "admin-receiver"
                ]
                await self.sendProtocolJSON(msg)
            }
        }

        webRTCManager.onSendSDP = { [weak self] callId, type, sdp in
            Task { @MainActor in
                guard let self else { return }
                let msg: [String: Any] = [
                    "subject": "negotiating",
                    "type": type,
                    "callId": callId,
                    "sdp": sdp,
                    "source": self.clientUID,
                    "dest": "admin-receiver",
                    "from": self.clientUID,
                    "to": "admin-receiver"
                ]
                await self.sendProtocolJSON(msg)
            }
        }

        webRTCManager.onSendIceCandidate = { [weak self] callId, sdpMid, sdpMLineIndex, candidate in
            Task { @MainActor in
                guard let self else { return }
                let msg: [String: Any] = [
                    "subject": "negotiating",
                    "type": "candidate",
                    "callId": callId,
                    "id": sdpMid,
                    "label": Int(sdpMLineIndex),
                    "candidate": candidate,
                    "source": self.clientUID,
                    "dest": "admin-receiver",
                    "from": self.clientUID,
                    "to": "admin-receiver"
                ]
                await self.sendProtocolJSON(msg)
            }
        }

        webRTCManager.onSendTrackUuid = { [weak self] callId, trackId, uuid, mediaStreamId in
            Task { @MainActor in
                guard let self else { return }
                let msg: [String: Any] = [
                    "subject": "track-uuid",
                    "callId": callId,
                    "trackId": trackId,
                    "uuid": uuid,
                    "mediaStreamId": mediaStreamId,
                    "source": self.clientUID,
                    "dest": "admin-receiver",
                    "from": self.clientUID,
                    "to": "admin-receiver"
                ]
                await self.sendProtocolJSON(msg)
            }
        }

        webRTCManager.onConnectionStateChanged = { [weak self] stateText in
            Task { @MainActor in
                guard let self else { return }
                self.webRTCConnectionState = stateText
                self.log("WebRTC Status: \(stateText)", category: "WebRTC")
            }
        }
    }

    // MARK: - Main Connection Flow (`LocalClientMessenger::nextConnectionStep`)

    public func connect(
        rawMeetingID: String,
        attendeeName: String,
        connectAsTeacher: Bool,
        config: SMARTBackendConfig,
        settings: UserSettings
    ) async {
        disconnect()

        let normalizedID = MeetingIDFactory.normalize(rawMeetingID)
        guard let route = MeetingIDFactory.resolve(normalizedID) else {
            let err = "Ungültige Sitzungs-ID. Bitte gib eine 6–8-stellige Nummer, eine 10-stellige Direkt-IP-ID oder DEMO ein."
            log(err, level: .error)
            phase = .error(err)
            return
        }

        let cleanName = attendeeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            let err = "Bitte gib deinen Namen ein."
            log(err, level: .error)
            phase = .error(err)
            return
        }

        self.activeConfig = config
        self.activeSettings = settings
        self.currentAttendeeName = cleanName
        self.currentConnectAsTeacher = connectAsTeacher
        self.clientUID = "{\(UUID().uuidString.lowercased())}"

        protocolLog.removeAll()
        phase = .resolvingMeetingID(normalizedID)
        log("Starte Verbindungsaufbau für Sitzungs-ID '\(normalizedID)' als '\(cleanName)' (UID: \(clientUID))")

        // Fetch live STUN/TURN credentials from DisplayNote in background for WebRTC
        Task { [weak self] in
            guard let self else { return }
            let creds = await StunTurnClient.fetchCredentials(config: config)
            let servers = StunTurnClient.buildRTCIceServers(from: creds, fallbackStunURL: config.stunURL)
            self.webRTCManager.configureIceServers(servers)
            if let creds {
                self.log("STUN/TURN REST API OK: \(creds.uris.count) Server geladen.")
            } else {
                self.log("Nutze Fallback STUN-Server: \(config.stunURL)", level: .warn)
            }
        }

        switch route {
        case .localLoopbackDemo(let sessionID):
            try? await Task.sleep(nanoseconds: 250_000_000)
            activeTransport = .simulated
            establishSimulatedSession(
                sessionID: sessionID,
                receiverName: "SMART Board MX Pro (Lokaler Mac-Testempfänger)",
                routeLabel: "Lokaler Loopback-Simulator (Ohne SMART Board)",
                attendeeName: cleanName,
                connectAsTeacher: connectAsTeacher,
                settings: settings
            )

        case .directIP(let ipAddress, let port, let rawUInt32):
            phase = .connectingDirectWSS(host: ipAddress, port: port)
            log("10-stellige Direkt-IP-ID (\(rawUInt32)) -> wss://\(ipAddress):\(port)")
            do {
                let connectedMsg = try await connectViaLocalWebSocket(
                    host: ipAddress,
                    port: port,
                    sessionID: normalizedID,
                    attendeeName: cleanName,
                    connectAsTeacher: connectAsTeacher,
                    config: config,
                    settings: settings
                )
                activeTransport = .websocket
                completeRealSessionConnection(
                    sessionID: normalizedID,
                    receiverName: "SMART Board (\(ipAddress):\(port))",
                    routeLabel: "Direkt-IP Secure WebSocket (wss://\(ipAddress):\(port))",
                    connectedMessage: connectedMsg,
                    attendeeName: cleanName,
                    connectAsTeacher: connectAsTeacher,
                    settings: settings
                )
            } catch {
                let errMsg = "Direkt-IP-Verbindung zu wss://\(ipAddress):\(port) fehlgeschlagen: \(error.localizedDescription)"
                log(errMsg, level: .error)
                cleanupTransports()
                phase = .error(errMsg)
            }

        case .cloudOrMDNS(let sessionID), .roomName(let sessionID):
            phase = .checkingBroadcastREST(sessionID)
            _ = await checkBroadcastEndpoint(sessionID: sessionID, config: config)

            phase = .connectingCloudXMPP(host: config.xmppHost, node: config.xmppNode)
            log("Verbinde XMPP (STARTTLS + SASL PLAIN) mit \(config.xmppHost):\(config.xmppPort)…")

            let xmpp = XMPPClient()
            self.xmppClient = xmpp

            do {
                let boundJID = try await xmpp.connect(config: config)
                log("XMPP verbunden & gebunden als \(boundJID)")

                let receiverInfo = try await xmpp.requestReceiverJid(meetingID: sessionID)
                log("ReceiverJidIq erhalten -> JID: \(receiverInfo.receiverJID), Status: \(receiverInfo.status), Services: \(receiverInfo.services.count)")

                // Try local WSS endpoints first (exact order from LocalClientMessenger::nextConnectionStep)
                var connectedViaWSS = false
                for service in receiverInfo.services {
                    phase = .connectingDirectWSS(host: service.host, port: service.port)
                    log("Versuche lokalen Empfänger-WebSocket wss://\(service.host):\(service.port) (\(service.name))…")
                    do {
                        let connectedMsg = try await connectViaLocalWebSocket(
                            host: service.host,
                            port: service.port,
                            sessionID: sessionID,
                            attendeeName: cleanName,
                            connectAsTeacher: connectAsTeacher,
                            config: config,
                            settings: settings,
                            timeout: 3.0
                        )
                        // LocalClientMessenger::onConnected() -> logoutXMPP()
                        xmpp.disconnect()
                        self.xmppClient = nil
                        activeTransport = .websocket
                        connectedViaWSS = true

                        completeRealSessionConnection(
                            sessionID: sessionID,
                            receiverName: "SMART Board (\(service.host):\(service.port))",
                            routeLabel: "Lokales SMART Board WSS (wss://\(service.host):\(service.port))",
                            connectedMessage: connectedMsg,
                            attendeeName: cleanName,
                            connectAsTeacher: connectAsTeacher,
                            settings: settings
                        )
                        break
                    } catch {
                        log("Lokaler WebSocket wss://\(service.host):\(service.port) nicht erreichbar: \(error.localizedDescription)", level: .warn)
                    }
                }

                // Fallback to XMPP Montage Signaling if local WSS didn't open (e.g. VLAN separation)
                if !connectedViaWSS {
                    log("Kein lokaler WebSocket erreichbar – nutze XMPP-Signaling-Tunnel zu \(receiverInfo.receiverJID).")
                    activeTransport = .xmpp(receiverJID: receiverInfo.receiverJID)
                    let connectedMsg = try await connectViaXMPPSignaling(
                        xmpp: xmpp,
                        receiverJID: receiverInfo.receiverJID,
                        sessionID: sessionID,
                        attendeeName: cleanName,
                        connectAsTeacher: connectAsTeacher,
                        config: config,
                        settings: settings
                    )
                    completeRealSessionConnection(
                        sessionID: sessionID,
                        receiverName: "SMART Board (\(sessionID))",
                        routeLabel: "XMPP-Signaling-Tunnel (\(receiverInfo.receiverJID))",
                        connectedMessage: connectedMsg,
                        attendeeName: cleanName,
                        connectAsTeacher: connectAsTeacher,
                        settings: settings
                    )
                }
            } catch {
                let errMsg = "Verbindung fehlgeschlagen: \(error.localizedDescription)"
                log(errMsg, level: .error)
                cleanupTransports()
                phase = .error(errMsg)
            }
        }
    }

    // MARK: - WSS & XMPP Handshakes

    private func connectViaLocalWebSocket(
        host: String,
        port: UInt16,
        sessionID: String,
        attendeeName: String,
        connectAsTeacher: Bool,
        config: SMARTBackendConfig,
        settings: UserSettings,
        timeout: TimeInterval = 4.0
    ) async throws -> [String: Any] {
        let ws = LocalWebSocketClient()
        self.localWSClient = ws

        ws.onMessage = { [weak self] json in
            Task { @MainActor in
                self?.handleIncomingSignalingMessage(json)
            }
        }
        ws.onDisconnect = { [weak self] reason in
            Task { @MainActor in
                guard let self else { return }
                self.failPendingHandshakes(with: LocalWebSocketClient.WSError.connectionClosed(reason))
                if case .connected(_, false) = self.phase {
                    self.log("Empfänger-WebSocket getrennt: \(reason)", level: .warn)
                    self.webRTCManager.stopCall(sendHangUp: false)
                    self.phase = .error("Verbindung zum SMART Board getrennt: \(reason)")
                }
            }
        }

        try await ws.connect(host: host, port: port, timeout: timeout)

        // Step 1: local-subscription
        let subMsg: [String: Any] = [
            "subject": "local-subscription",
            "localSubscription": [
                "uid": clientUID,
                "channel": sessionID,
                "flavour": config.flavour
            ]
        ]
        log("WSS -> Sende local-subscription (channel=\(sessionID), flavour=\(config.flavour))")
        async let waitSub = awaitLocalSubscriptionReply(timeout: 6.0)
        try await ws.send(jsonObject: subMsg)
        let subResp = try await waitSub
        log("WSS <- local-subscription bestätigt: \(subResp["subject"] ?? "ok")")

        // Step 2: connect + node payload
        let connectMsg = buildConnectPayload(
            sessionID: sessionID,
            attendeeName: attendeeName,
            connectAsTeacher: connectAsTeacher,
            config: config,
            settings: settings,
            isWebSocket: true
        )
        log("WSS -> Sende connect (node.name=\(attendeeName), meetingId=\(sessionID))")
        async let waitConn = awaitMontageConnectedReply(timeout: 8.0)
        try await ws.send(jsonObject: connectMsg)
        return try await waitConn
    }

    private func connectViaXMPPSignaling(
        xmpp: XMPPClient,
        receiverJID: String,
        sessionID: String,
        attendeeName: String,
        connectAsTeacher: Bool,
        config: SMARTBackendConfig,
        settings: UserSettings
    ) async throws -> [String: Any] {
        xmpp.startListening(
            onSignalingMessage: { [weak self] json in
                Task { @MainActor in
                    self?.handleIncomingSignalingMessage(json)
                }
            },
            onDisconnected: { [weak self] reason in
                Task { @MainActor in
                    guard let self else { return }
                    self.failPendingHandshakes(with: XMPPError.connectionFailed(reason))
                    if case .connected(_, false) = self.phase {
                        self.log("XMPP-Signaling getrennt: \(reason)", level: .warn)
                        self.webRTCManager.stopCall(sendHangUp: false)
                        self.phase = .error("XMPP-Verbindung getrennt: \(reason)")
                    }
                }
            }
        )

        let connectMsg = buildConnectPayload(
            sessionID: sessionID,
            attendeeName: attendeeName,
            connectAsTeacher: connectAsTeacher,
            config: config,
            settings: settings,
            isWebSocket: false
        )
        log("XMPP -> Sende connect-to-meeting an \(receiverJID)")
        async let waitConn = awaitMontageConnectedReply(timeout: 10.0)
        try await xmpp.sendMontageSignalingJSON(connectMsg, to: receiverJID, clientUID: clientUID)
        return try await waitConn
    }

    private func buildConnectPayload(
        sessionID: String,
        attendeeName: String,
        connectAsTeacher: Bool,
        config: SMARTBackendConfig,
        settings: UserSettings,
        isWebSocket: Bool
    ) -> [String: Any] {
        let node: [String: Any] = [
            "uid": clientUID,
            "name": attendeeName,
            "width": settings.resolution.width,
            "height": settings.resolution.height,
            "deviceOS": "osx",
            "deviceType": "desktop",
            "receiver": false,
            "activeDisplay": false,
            "montageVersion": config.versionName,
            "screenLabel": "screen",
            "audioLabel": "audio",
            "cameraLabel": "camera",
            "mutedScreen": false,
            "mutedMic": true,
            "touchback-control": settings.touchbackControlEnabled,
            "viewingActiveDisplay": false,
            "presentation": false,
            "teacher": connectAsTeacher ? 1 : 0,
            "connection-status": 1,
            "reconnect-allow": true,
            "preview-screen-allow": true,
            "webSocket": isWebSocket
        ]

        return [
            "subject": "connect",
            "from": clientUID,
            "to": "admin-receiver",
            "source": clientUID,
            "meetingId": sessionID,
            "branding": config.flavour,
            "body": [
                "node": node
            ]
        ]
    }

    private func awaitLocalSubscriptionReply(timeout: TimeInterval) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { continuation in
            self.localSubscriptionContinuation = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if let cont = self?.localSubscriptionContinuation {
                    self?.localSubscriptionContinuation = nil
                    cont.resume(throwing: LocalWebSocketClient.WSError.timeout("Keine local-subscription Antwort vom Empfänger"))
                }
            }
        }
    }

    private func awaitMontageConnectedReply(timeout: TimeInterval) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { continuation in
            self.montageConnectedContinuation = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if let cont = self?.montageConnectedContinuation {
                    self?.montageConnectedContinuation = nil
                    cont.resume(throwing: LocalWebSocketClient.WSError.timeout("Keine connected_to_montage Antwort vom SMART Board"))
                }
            }
        }
    }

    private func failPendingHandshakes(with error: Error) {
        if let sub = localSubscriptionContinuation {
            localSubscriptionContinuation = nil
            sub.resume(throwing: error)
        }
        if let conn = montageConnectedContinuation {
            montageConnectedContinuation = nil
            conn.resume(throwing: error)
        }
    }

    // MARK: - Outgoing & Incoming Montage Protocol Dispatch

    public func startScreenSharingStream(settings: UserSettings) async {
        self.activeSettings = settings
        guard case .connected(_, let isSim) = phase else { return }
        if isSim {
            setLocalPresenting(true)
            return
        }

        let fps = settings.highFrameRate60FPS ? 60 : 30
        let callId = UUID().uuidString.lowercased()

        if activeDisplayAllowed {
            let activeDisplayMsg: [String: Any] = [
                "subject": "active-display-change",
                "target": clientUID,
                "from": clientUID,
                "source": clientUID,
                "to": "admin-receiver",
                "activate": true
            ]
            await sendProtocolJSON(activeDisplayMsg)
        } else {
            log("Empfänger meldete activeDisplayAllow=false – starte direkt WebRTC call-up.", level: .debug)
        }
        webRTCManager.startOutgoingCall(callId: callId, resolution: settings.resolution, fps: fps)
        setLocalPresenting(true)
    }

    public func stopScreenSharingStream() async {
        guard case .connected(_, let isSim) = phase else { return }
        setLocalPresenting(false)
        if isSim { return }

        webRTCManager.stopCall(sendHangUp: true)
        if activeDisplayAllowed {
            let stopDisplayMsg: [String: Any] = [
                "subject": "active-display-change",
                "target": clientUID,
                "from": clientUID,
                "source": clientUID,
                "to": "admin-receiver",
                "activate": false
            ]
            await sendProtocolJSON(stopDisplayMsg)
        }
    }

    private func sendProtocolJSON(_ json: [String: Any]) async {
        switch activeTransport {
        case .none, .simulated:
            return
        case .websocket:
            guard let ws = localWSClient else { return }
            do {
                try await ws.send(jsonObject: json)
            } catch {
                log("WSS Sende-Fehler (\(json["subject"] ?? "?")): \(error.localizedDescription)", level: .warn)
            }
        case .xmpp(let receiverJID):
            guard let xmpp = xmppClient else { return }
            do {
                try await xmpp.sendMontageSignalingJSON(json, to: receiverJID, clientUID: clientUID)
            } catch {
                log("XMPP Sende-Fehler (\(json["subject"] ?? "?")): \(error.localizedDescription)", level: .warn)
            }
        }
    }

    private func handleIncomingSignalingMessage(_ json: [String: Any]) {
        guard let subject = json["subject"] as? String else {
            log("Signaling-Nachricht ohne 'subject' erhalten", level: .warn)
            return
        }

        switch subject {
        case "local-subscription":
            if let cont = localSubscriptionContinuation {
                localSubscriptionContinuation = nil
                let state = (json["localSubscription"] as? [String: Any])?["state"] as? String ?? "ok"
                if state == "ok" || state.isEmpty {
                    cont.resume(returning: json)
                } else {
                    cont.resume(throwing: LocalWebSocketClient.WSError.connectionClosed("local-subscription abgelehnt: \(state)"))
                }
            }

        case "connected_to_montage":
            if let cont = montageConnectedContinuation {
                montageConnectedContinuation = nil
                cont.resume(returning: json)
            }

        case "connection-refused":
            let reason = (json["reason"] as? String) ?? "Vom SMART Board abgelehnt"
            if let cont = montageConnectedContinuation {
                montageConnectedContinuation = nil
                cont.resume(throwing: LocalWebSocketClient.WSError.connectionClosed(reason))
            } else {
                phase = .error("Verbindung abgelehnt: \(reason)")
            }

        case "call-up":
            if let callId = json["callId"] as? String {
                let fps = activeSettings.highFrameRate60FPS ? 60 : 30
                log("<- call-up erhalten (\(callId))")
                let alreadyPresenting = participants.first(where: { $0.isLocalUser })?.isPresenting ?? false
                if !alreadyPresenting {
                    Task { await self.onRemoteStartShareRequested?() }
                }
                webRTCManager.handleIncomingCallUp(callId: callId, resolution: activeSettings.resolution, fps: fps)
            }

        case "accept-call":
            if let callId = json["callId"] as? String {
                log("<- accept-call erhalten (\(callId))")
                webRTCManager.handleAcceptCall(callId: callId)
            }

        case "hang-up":
            let callId = (json["callId"] as? String) ?? ""
            log("<- hang-up erhalten (\(callId))")
            webRTCManager.stopCall(sendHangUp: false)
            setLocalPresenting(false)
            Task { await self.onRemoteStopShareRequested?() }

        case "active-display-response":
            let success = (json["body"] as? [String: Any])?["success"] as? Bool ?? false
            log("<- active-display-response (success=\(success))")

        case "presentation":
            let body = json["body"] as? [String: Any]
            let msg = (body?["message"] as? String) ?? ""
            let presId = (body?["presentationId"] as? String) ?? ""
            log("<- presentation (\(msg), id=\(presId))")
            if msg == "invite" {
                if !presId.isEmpty {
                    let reply: [String: Any] = [
                        "subject": "result-presentation",
                        "from": clientUID,
                        "source": clientUID,
                        "to": "admin-receiver",
                        "dest": "admin-receiver",
                        "body": [
                            "presentationId": presId,
                            "message": "accept",
                            "success": true
                        ]
                    ]
                    Task { await self.sendProtocolJSON(reply) }
                }
                Task { await self.onRemoteStartShareRequested?() }
            } else if msg == "kick" || msg == "leave" {
                Task { await self.onRemoteStopShareRequested?() }
            }

        case "negotiating":
            let callId = (json["callId"] as? String) ?? ""
            let type = (json["type"] as? String) ?? ""
            if type == "candidate" {
                let cand = (json["candidate"] as? String) ?? ""
                let sdpMid = (json["id"] as? String) ?? "0"
                let mLine = Int32((json["label"] as? Int) ?? 0)
                webRTCManager.handleRemoteIceCandidate(callId: callId, sdpMid: sdpMid, sdpMLineIndex: mLine, candidate: cand)
            } else if type == "offer" || type == "answer" || type == "pranswer" {
                let sdp = (json["sdp"] as? String) ?? ""
                log("<- SDP \(type) erhalten (\(sdp.count) Bytes)")
                webRTCManager.handleRemoteSDP(callId: callId, type: type, sdp: sdp)
            }

        case "track-uuid":
            let trackId = (json["trackId"] as? String) ?? ""
            log("<- track-uuid erhalten (trackId=\(trackId))")

        case "receiver-disconnect", "client-disconnect":
            if subject == "receiver-disconnect" {
                log("SMART Board hat die Sitzung beendet.", level: .warn)
                webRTCManager.stopCall(sendHangUp: false)
                cleanupTransports()
                phase = .error("Das SMART Board hat die Sitzung beendet.")
            }

        default:
            log("<- \(subject)")
        }
    }

    // MARK: - REST & Live Diagnostic Self-Test

    private func checkBroadcastEndpoint(sessionID: String, config: SMARTBackendConfig) async -> Bool {
        guard let url = URL(string: "\(config.restHost)/api/v1/broadcast/\(sessionID)") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 2.0
        request.setValue(config.channel, forHTTPHeaderField: "X-App-Environment")
        request.setValue(config.appId, forHTTPHeaderField: "X-App-Id")
        request.setValue(config.flavour, forHTTPHeaderField: "X-App-Flavour")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                log("BroadcastManager HTTP \(http.statusCode) für \(sessionID)", level: .debug)
                return (200..<300).contains(http.statusCode)
            }
        } catch {
            log("BroadcastManager Hinweis: \(error.localizedDescription)", level: .debug)
        }
        return false
    }

    /// Runs an end-to-end live probe against DisplayNote Cloud servers (`xmpp.displaynote.com:443` & `stun-turn-rest-api.displaynote.com`)
    /// so the user can verify cloud signaling & STUN/TURN reachability from anywhere.
    public func runLiveConnectivitySelfTest(config: SMARTBackendConfig) async -> String {
        var report: [String] = []
        log("Starte Live-Verbindungstest (XMPP + STUN/TURN)...")

        // 1. STUN/TURN REST API
        if let creds = await StunTurnClient.fetchCredentials(config: config) {
            report.append("STUN/TURN REST: OK (\(creds.uris.count) Server, TTL \(creds.ttl)s)")
        } else {
            report.append("STUN/TURN REST: FEHLGESCHLAGEN (siehe macmirror.log)")
        }

        // 2. XMPP STARTTLS + SASL PLAIN + RequestReceiverJidIq("090006")
        let probeXMPP = XMPPClient()
        do {
            let jid = try await probeXMPP.connect(config: config)
            report.append("XMPP STARTTLS & SASL PLAIN: OK (\(jid))")
            do {
                let res = try await probeXMPP.requestReceiverJid(meetingID: "090006")
                report.append("RequestReceiverJidIq('090006'): Aktiv -> \(res.receiverJID) (\(res.services.count) Services)")
            } catch let xmppErr as XMPPError {
                if case .meetingError(let code, let msg) = xmppErr {
                    report.append("RequestReceiverJidIq('090006'): Server-Antwort HTTP/XMPP \(code) (\(msg))")
                } else {
                    report.append("RequestReceiverJidIq: \(xmppErr.localizedDescription)")
                }
            }
            probeXMPP.disconnect()
        } catch {
            report.append("XMPP STARTTLS: FEHLER (\(error.localizedDescription))")
        }

        let summary = report.joined(separator: "\n")
        log("Live-Test Ergebnis:\n\(summary)")
        return summary
    }

    // MARK: - Session Initialization Helpers

    private func completeRealSessionConnection(
        sessionID: String,
        receiverName: String,
        routeLabel: String,
        connectedMessage: [String: Any],
        attendeeName: String,
        connectAsTeacher: Bool,
        settings: UserSettings
    ) {
        if let modMode = connectedMessage["moderatorMode"] as? Bool {
            self.isModeratorModeEnabled = modMode
        }
        self.activeDisplayAllowed = (connectedMessage["activeDisplayAllow"] as? Bool) ?? true

        var parsedParticipants: [SessionParticipant] = [
            SessionParticipant(
                id: clientUID,
                name: attendeeName,
                isLocalUser: true,
                isTeacherOrModerator: connectAsTeacher,
                isPresenting: false,
                isInGridView: false,
                devicePlatform: "macOS Native (arm64)"
            )
        ]

        let rawNodes = (connectedMessage["body"] as? [String: Any])?["nodes"] as? [[String: Any]]
            ?? (connectedMessage["nodes"] as? [[String: Any]])
        if let nodes = rawNodes {
            for node in nodes {
                let uid = (node["uid"] as? String) ?? UUID().uuidString
                if uid == clientUID { continue }
                let name = (node["name"] as? String) ?? "Teilnehmer"
                let os = (node["deviceOS"] as? String) ?? ""
                let dt = (node["deviceType"] as? String) ?? ""
                let isMod = ((node["teacher"] as? Int) ?? 0) > 0
                let isPres = (node["activeDisplay"] as? Bool) ?? false
                parsedParticipants.append(
                    SessionParticipant(
                        id: uid,
                        name: name,
                        isLocalUser: false,
                        isTeacherOrModerator: isMod,
                        isPresenting: isPres,
                        devicePlatform: "\(os) \(dt)".trimmingCharacters(in: .whitespaces)
                    )
                )
            }
        }

        self.activeSessionID = sessionID
        self.connectedReceiverName = receiverName
        self.isLocalTeacher = connectAsTeacher
        self.isGridViewEnabled = false
        self.isRemoteControlActive = false
        self.participants = parsedParticipants

        self.telemetry.resolution = "\(settings.resolution.width)×\(settings.resolution.height)"
        self.telemetry.fps = settings.highFrameRate60FPS ? 60 : 30
        self.telemetry.bitrateKbps = settings.resolution == .p4K ? 8000 : (settings.resolution == .p1080 ? 4044 : 2500)
        self.telemetry.transportProtocol = activeTransport.descriptionText
        self.telemetry.audioState = settings.shareSystemAudio
            ? (settings.muteLocalAudioDuringShare ? "Systemaudio aktiv (Mac lokal stumm)" : "Systemaudio aktiv (48 kHz Stereo)")
            : "Audio deaktiviert"

        self.phase = .connected(routeDescription: routeLabel, isSimulatedReceiver: false)
        log("ECHTE Sitzung \(sessionID) verbunden mit \"\(receiverName)\" über \(routeLabel)")
    }

    private func establishSimulatedSession(
        sessionID: String,
        receiverName: String,
        routeLabel: String,
        attendeeName: String,
        connectAsTeacher: Bool,
        settings: UserSettings
    ) {
        self.activeSessionID = sessionID
        self.connectedReceiverName = receiverName
        self.isLocalTeacher = connectAsTeacher
        self.isGridViewEnabled = false
        self.isRemoteControlActive = false

        self.telemetry.resolution = "\(settings.resolution.width)×\(settings.resolution.height)"
        self.telemetry.fps = settings.highFrameRate60FPS ? 60 : 30
        self.telemetry.bitrateKbps = settings.resolution == .p4K ? 8000 : (settings.resolution == .p1080 ? 4044 : 2500)
        self.telemetry.transportProtocol = "Lokaler Loopback-Simulator"
        self.telemetry.audioState = settings.shareSystemAudio
            ? (settings.muteLocalAudioDuringShare ? "Systemaudio aktiv (Mac lokal stumm)" : "Systemaudio aktiv (48 kHz Stereo)")
            : "Audio deaktiviert"

        self.participants = [
            SessionParticipant(
                id: "local-user",
                name: attendeeName,
                isLocalUser: true,
                isTeacherOrModerator: connectAsTeacher,
                isPresenting: false,
                isInGridView: false,
                devicePlatform: "macOS Native (arm64)"
            ),
            SessionParticipant(
                id: "sample-student-1",
                name: "Lukas Weber (iPad Air)",
                isLocalUser: false,
                isTeacherOrModerator: false,
                isPresenting: false,
                isInGridView: false,
                devicePlatform: "iPadOS 17 (B2P_LIVEKIT)"
            ),
            SessionParticipant(
                id: "sample-student-2",
                name: "Sophie Becker (MacBook Air)",
                isLocalUser: false,
                isTeacherOrModerator: false,
                isPresenting: false,
                isInGridView: false,
                devicePlatform: "macOS 14"
            )
        ]

        if sharedItems.isEmpty {
            sharedItems = [
                SharedMediaItem(
                    title: "SMART Mirror Help & Dokumentation",
                    subtitleOrURL: "https://www.smarttech.com/smartmirrorhelp",
                    mediaType: .link,
                    senderName: receiverName
                ),
                SharedMediaItem(
                    title: "Physik_Optik_Arbeitsblatt.pdf",
                    subtitleOrURL: "Geteiltes PDF-Handout",
                    mediaType: .pdf,
                    fileSizeBytes: 1_458_200,
                    senderName: "Sophie Becker (MacBook Air)"
                ),
                SharedMediaItem(
                    title: "Experiment_Ergebnisse.zip",
                    subtitleOrURL: "ZIP-Archiv (Media.TypeZip Bugfix verifiziert)",
                    mediaType: .zip,
                    fileSizeBytes: 4_821_900,
                    senderName: attendeeName
                )
            ]
        }

        self.phase = .connected(routeDescription: routeLabel, isSimulatedReceiver: true)
        log("DEMO-Sitzung \(sessionID) verbunden mit \"\(receiverName)\" [Moderator/Lehrer: \(connectAsTeacher ? "Ja" : "Nein")]")
    }

    private func cleanupTransports() {
        failPendingHandshakes(with: LocalWebSocketClient.WSError.connectionClosed("Verbindung getrennt"))
        localWSClient?.disconnect()
        localWSClient = nil
        xmppClient?.disconnect()
        xmppClient = nil
        activeTransport = .none
    }

    public func disconnect() {
        if case .connected(_, let isSim) = phase, !isSim {
            let msg: [String: Any] = [
                "subject": "disconnect",
                "from": clientUID,
                "to": "admin-receiver",
                "source": clientUID
            ]
            Task { await sendProtocolJSON(msg) }
        }
        webRTCManager.stopCall(sendHangUp: false)
        cleanupTransports()
        activeSessionID = ""
        connectedReceiverName = ""
        isGridViewEnabled = false
        isRemoteControlActive = false
        activeDisplayAllowed = true
        webRTCConnectionState = "Bereit"
        phase = .disconnected
        log("Verbindung getrennt.")
    }

    // MARK: - Participant & Moderator Actions

    public func setLocalPresenting(_ presenting: Bool) {
        for idx in participants.indices {
            if participants[idx].isLocalUser {
                participants[idx].isPresenting = presenting
                if isGridViewEnabled && presenting {
                    participants[idx].isInGridView = true
                }
            } else if presenting && !isGridViewEnabled {
                participants[idx].isPresenting = false
            }
        }
        log(presenting ? "Lokale Bildschirmfreigabe an Hauptdisplay gestartet." : "Lokale Bildschirmfreigabe beendet.")
    }

    public func toggleParticipantPresentation(participantID: String) {
        guard let idx = participants.firstIndex(where: { $0.id == participantID }) else { return }
        let newState = !participants[idx].isPresenting
        if !isGridViewEnabled && newState {
            for i in participants.indices {
                participants[i].isPresenting = false
            }
        }
        participants[idx].isPresenting = newState
        if isGridViewEnabled {
            participants[idx].isInGridView = newState
        }
        log("Teilnehmer \"\(participants[idx].name)\" Präsentationsstatus -> \(newState ? "Aktiv" : "Gestoppt")")
    }

    public func toggleGridView() {
        isGridViewEnabled.toggle()
        if isGridViewEnabled {
            isRemoteControlActive = false
            for idx in participants.indices {
                participants[idx].isInGridView = participants[idx].isPresenting
            }
            log("Grid View (Mehrfach-Teilen bis zu 4 Teilnehmer) aktiviert.")
        } else {
            for idx in participants.indices {
                participants[idx].isInGridView = false
            }
            log("Grid View beendet.")
        }
    }

    public func removeParticipant(id: String) {
        guard let idx = participants.firstIndex(where: { $0.id == id && !$0.isLocalUser }) else { return }
        let removed = participants.remove(at: idx)
        log("Teilnehmer \"\(removed.name)\" wurde aus der Sitzung entfernt.")
    }

    // MARK: - Shared Items Actions

    public func addSharedWebLink(urlString: String, senderName: String) -> Bool {
        var trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        guard let url = URL(string: trimmed), url.host != nil else { return false }

        let item = SharedMediaItem(
            title: url.host ?? trimmed,
            subtitleOrURL: trimmed,
            mediaType: .link,
            senderName: senderName
        )
        sharedItems.insert(item, at: 0)
        log("Web-Link geteilt: \(trimmed)")
        return true
    }

    public func addSharedFile(fileURL: URL, senderName: String) {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        let mediaType = SharedMediaItem.MediaType.infer(from: fileURL)
        let item = SharedMediaItem(
            title: fileURL.lastPathComponent,
            subtitleOrURL: fileURL.path,
            mediaType: mediaType,
            fileSizeBytes: size,
            senderName: senderName,
            localFileURL: fileURL
        )
        sharedItems.insert(item, at: 0)
        log("Datei geteilt: \(fileURL.lastPathComponent) (\(mediaType.rawValue), \(item.formattedSize))")
    }

    public func togglePresentSharedItem(id: String) {
        guard let idx = sharedItems.firstIndex(where: { $0.id == id }) else { return }
        let newState = !sharedItems[idx].isBeingPresented
        for i in sharedItems.indices {
            sharedItems[i].isBeingPresented = false
        }
        sharedItems[idx].isBeingPresented = newState
        log(newState ? "Präsentiere Medium auf Hauptdisplay: \(sharedItems[idx].title)" : "Medienpräsentation beendet.")
    }

    public func removeSharedItem(id: String) {
        if let idx = sharedItems.firstIndex(where: { $0.id == id }) {
            let removed = sharedItems.remove(at: idx)
            log("Geteiltes Element entfernt: \(removed.title)")
        }
    }
}
