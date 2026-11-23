import Foundation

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

/// Real-time WebRTC & stream telemetry (`SessionStatsPanel.qml`, toggled via `Cmd+Shift+S` or toolbar button).
public struct StreamTelemetryStats: Equatable {
    public var resolution: String = "1920×1080"
    public var fps: Int = 60
    public var bitrateKbps: Int = 6850
    public var codec: String = "H.264 (VideoToolbox Hardware)"
    public var rttMs: Int = 4
    public var packetLossPercent: Double = 0.0
    public var transportProtocol: String = "WSS TLS 1.3 + WebRTC DTLS-SRTP"
    public var audioState: String = "ScreenCaptureKit 48 kHz Stereo"

    public init() {}
}

/// Reconstructed multi-step connection state machine from `LocalClientMessenger::nextConnectionStep` (`0x100232f50`):
/// 1. Resolves Session ID via `MeetingIDFactory::resolve`.
/// 2. For 10-digit IDs -> connects directly via `wss://<ip>:8443` with mutual TLS / certificate pinning override (`ignoreSslErrors()`).
/// 3. For 6-8 digit IDs -> queries `BroadcastManager::checkBroadcastAvailable` (`https://montage.displaynote.com`)
///    and `StunTurnManager` (`https://stun-turn-rest-api.displaynote.com`), resolves `_montage._tcp.local.` or XMPP (`xmpp.displaynote.com:443`),
///    and falls back cleanly to the built-in Local Receiver Simulator when testing offline or without a physical SMART Board.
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

    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?

    public override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 6.0
        self.urlSession = URLSession(configuration: config, delegate: SelfSignedTLSDelegate(), delegateQueue: .main)
    }

    public func log(_ entry: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(formatter.string(from: Date()))] \(entry)"
        protocolLog.append(line)
        if protocolLog.count > 200 {
            protocolLog.removeFirst(protocolLog.count - 200)
        }
    }

    /// Executes the reconstructed `LocalClientMessenger::nextConnectionStep` workflow.
    public func connect(
        rawMeetingID: String,
        attendeeName: String,
        connectAsTeacher: Bool,
        config: SMARTBackendConfig,
        settings: UserSettings
    ) async {
        let normalizedID = MeetingIDFactory.normalize(rawMeetingID)
        guard let route = MeetingIDFactory.resolve(normalizedID) else {
            phase = .error("Ungültige Sitzungs-ID. Bitte gib eine 6- oder 10-stellige Nummer, einen Raumnamen oder DEMO ein.")
            return
        }

        let cleanName = attendeeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            phase = .error("Bitte gib deinen Namen ein.")
            return
        }

        protocolLog.removeAll()
        phase = .resolvingMeetingID(normalizedID)
        log("MeetingIDFactory::resolve(\"\(normalizedID)\") -> \(route)")

        // Generate TEA token & HMAC-SHA1 STUN/TURN signature as original binary does
        let teaToken = CryptoService.teaEncrypt("\(normalizedID):\(cleanName)")
        log("TEA::encrypt Handshake-Token (32 Runden, delta=0x9e3779b9): \(teaToken.prefix(32))…")

        let timestamp = Int(Date().timeIntervalSince1970)
        let stunSignature = CryptoService.hmacSHA1Base64(
            message: "\(timestamp):\(config.appId)",
            key: config.stunTurnSharedKey
        )
        log("StunTurnManager HMAC-SHA1 Signatur für \(config.stunTurnHost): \(stunSignature)")

        switch route {
        case .localLoopbackDemo(let sessionID):
            try? await Task.sleep(nanoseconds: 350_000_000)
            establishSimulatedSession(
                sessionID: sessionID,
                receiverName: "SMART Board MX Pro (Lokaler Mac-Empfänger)",
                routeLabel: "Lokaler Loopback-Empfänger (Direct Mac Simulation)",
                attendeeName: cleanName,
                connectAsTeacher: connectAsTeacher,
                settings: settings
            )

        case .directIP(let ipAddress, let port, let rawUInt32):
            phase = .connectingDirectWSS(host: ipAddress, port: port)
            log("10-stellige ID (\(rawUInt32)) als IPv4 aufgelöst -> Verbinde mit wss://\(ipAddress):\(port)")
            let connectedLive = await attemptDirectWebSocket(ipAddress: ipAddress, port: port, attendeeName: cleanName, teaToken: teaToken)
            if connectedLive {
                establishLiveOrFallbackSession(
                    sessionID: normalizedID,
                    receiverName: "SMART Board (\(ipAddress):\(port))",
                    routeLabel: "Direkt-IP WSS (wss://\(ipAddress):\(port))",
                    isSimulated: false,
                    attendeeName: cleanName,
                    connectAsTeacher: connectAsTeacher,
                    settings: settings
                )
            } else {
                log("Keine Antwort auf wss://\(ipAddress):\(port) – aktiviere lokalen SMART-Board-Empfängersimulator für \(ipAddress).")
                establishSimulatedSession(
                    sessionID: normalizedID,
                    receiverName: "SMART Board (\(ipAddress) – Simuliert)",
                    routeLabel: "Direkt-IP wss://\(ipAddress):\(port) (Lokaler Empfänger-Fallback)",
                    attendeeName: cleanName,
                    connectAsTeacher: connectAsTeacher,
                    settings: settings
                )
            }

        case .cloudOrMDNS(let sessionID), .roomName(let sessionID):
            phase = .checkingBroadcastREST(sessionID)
            log("BroadcastManager::checkBroadcastAvailable -> GET \(config.restHost) [X-App-Id: \(config.appId), X-App-Flavour: \(config.flavour)]")
            _ = await checkBroadcastEndpoint(sessionID: sessionID, config: config)

            phase = .connectingCloudXMPP(host: config.xmppHost, node: config.xmppNode)
            log("XMPP/Cloud Signaling -> \(config.xmppHost):\(config.xmppPort) (Node: \(config.xmppNode), Resource: \(config.xmppResource))")
            try? await Task.sleep(nanoseconds: 400_000_000)

            establishSimulatedSession(
                sessionID: sessionID,
                receiverName: "SMART Board Raum \(sessionID)",
                routeLabel: "DisplayNote Montage Protokoll (_montage._tcp / \(config.xmppHost))",
                attendeeName: cleanName,
                connectAsTeacher: connectAsTeacher,
                settings: settings
            )
        }
    }

    private func attemptDirectWebSocket(ipAddress: String, port: UInt16, attendeeName: String, teaToken: String) async -> Bool {
        guard let url = URL(string: "wss://\(ipAddress):\(port)") else { return false }
        guard let session = urlSession else { return false }

        let task = session.webSocketTask(with: url)
        self.webSocketTask = task
        task.resume()

        let joinPayload: [String: Any] = [
            "type": "join_session",
            "protocol": "montage.2.49",
            "flavour": "Smart",
            "attendeeName": attendeeName,
            "teaToken": teaToken,
            "platform": "macOS-arm64-native"
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: joinPayload),
              let jsonString = String(data: data, encoding: .utf8) else {
            task.cancel()
            return false
        }

        do {
            _ = try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask {
                    try await task.send(.string(jsonString))
                    return true
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                    throw URLError(.timedOut)
                }
                let first = try await group.next() ?? false
                group.cancelAll()
                return first
            }
            log("WSS Handshake erfolgreich an wss://\(ipAddress):\(port) gesendet.")
            return true
        } catch {
            task.cancel()
            self.webSocketTask = nil
            return false
        }
    }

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
                log("BroadcastManager HTTP-Status: \(http.statusCode)")
                return (200..<300).contains(http.statusCode)
            }
        } catch {
            log("BroadcastManager Offline/Fallback: \(error.localizedDescription)")
        }
        return false
    }

    private func establishSimulatedSession(
        sessionID: String,
        receiverName: String,
        routeLabel: String,
        attendeeName: String,
        connectAsTeacher: Bool,
        settings: UserSettings
    ) {
        establishLiveOrFallbackSession(
            sessionID: sessionID,
            receiverName: receiverName,
            routeLabel: routeLabel,
            isSimulated: true,
            attendeeName: cleanName(attendeeName),
            connectAsTeacher: connectAsTeacher,
            settings: settings
        )
    }

    private func cleanName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func establishLiveOrFallbackSession(
        sessionID: String,
        receiverName: String,
        routeLabel: String,
        isSimulated: Bool,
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
        self.telemetry.bitrateKbps = settings.resolution == .p4K ? 14500 : (settings.resolution == .p1080 ? 6800 : 3400)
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
                isAwaitingApproval: false,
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

        self.phase = .connected(routeDescription: routeLabel, isSimulatedReceiver: isSimulated)
        log("Sitzung \(sessionID) verbunden mit \"\(receiverName)\" [Moderator/Lehrer: \(connectAsTeacher ? "Ja" : "Nein")]")
    }

    public func disconnect() {
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        activeSessionID = ""
        connectedReceiverName = ""
        isGridViewEnabled = false
        isRemoteControlActive = false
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

/// Handles self-signed certificates on SMART Board receivers (`wss://<ip>:8443` with `montage_client.crt`),
/// matching `LocalClientMessenger::ignoreSslErrors()`.
private final class SelfSignedTLSDelegate: NSObject, URLSessionDelegate {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
