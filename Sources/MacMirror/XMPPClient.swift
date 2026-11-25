import Foundation

public struct XMPPServiceDefinition: Equatable, Codable, Sendable {
    public let name: String
    public let host: String
    public let port: UInt16

    public init(name: String, host: String, port: UInt16) {
        self.name = name
        self.host = host
        self.port = port
    }
}

public struct ReceiverJidResponse: Equatable, Sendable {
    public let meetingID: String
    public let meetingUUID: String
    public let receiverJID: String
    public let status: String
    public let branding: String
    public let services: [XMPPServiceDefinition]

    public init(
        meetingID: String,
        meetingUUID: String,
        receiverJID: String,
        status: String,
        branding: String,
        services: [XMPPServiceDefinition]
    ) {
        self.meetingID = meetingID
        self.meetingUUID = meetingUUID
        self.receiverJID = receiverJID
        self.status = status
        self.branding = branding
        self.services = services
    }
}

public enum XMPPError: Error, LocalizedError, Equatable {
    case connectionFailed(String)
    case startTLSFailed(String)
    case authenticationFailed(String)
    case bindFailed(String)
    case timeout
    case meetingError(code: Int, message: String)
    case parseError(String)

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let msg):
            return "XMPP-Verbindungsfehler: \(msg)"
        case .startTLSFailed(let msg):
            return "XMPP STARTTLS fehlgeschlagen: \(msg)"
        case .authenticationFailed(let msg):
            return "XMPP-Authentifizierung fehlgeschlagen: \(msg)"
        case .bindFailed(let msg):
            return "XMPP Resource-Bind fehlgeschlagen: \(msg)"
        case .timeout:
            return "Zeitüberschreitung bei der XMPP-Server-Antwort."
        case .meetingError(let code, let message):
            return "Sitzungsfehler (HTTP/XMPP \(code)): \(message)"
        case .parseError(let msg):
            return "XMPP XML-Analysefehler: \(msg)"
        }
    }
}

/// Pure-Swift RFC 6120 XMPP STARTTLS + SASL PLAIN + Resource Bind client reconstructed from
/// `xmpp::XMPPClient` & `XMPPMessenger` (`SMARTMirrorApp`).
/// Supports both initial 6–8 digit Meeting ID resolution (`RequestReceiverJidIq`)
/// and full XMPP Montage Signaling fallback (`https://www.swoopit.com/ns/montage-signaling`).
public final class XMPPClient: @unchecked Sendable {
    private let logger = FileLogger.shared
    private let ioQueue = DispatchQueue(label: "com.smarttech.smartmirrorapp.native.xmpp", qos: .userInitiated)
    private let stateLock = NSLock()

    private var inputStream: InputStream?
    private var outputStream: OutputStream?
    private var rawDataBuffer = Data()

    private var activeConfig: SMARTBackendConfig?
    private var boundFullJID: String = ""
    private var isConnectedFlag: Bool = false
    private var isListeningFlag: Bool = false
    private var listeningCancelFlag: Bool = false

    public var boundJID: String {
        stateLock.withLock { boundFullJID }
    }

    public init() {}

    deinit {
        disconnectSync()
    }

    // MARK: - Connection & STARTTLS + SASL PLAIN

    /// Connects to `xmppHost:xmppPort` (default `xmpp.displaynote.com:443`), negotiates mid-stream STARTTLS,
    /// performs SASL PLAIN authentication, binds resource `X/{UUID}`, and returns the bound full JID.
    public func connect(config: SMARTBackendConfig) async throws -> String {
        // Check if strict TLS fails due to missing intermediate CA; if so, retry with relaxed validation
        // matching `xmpp::XMPPClient::onSSLErrors`.
        do {
            return try await connectInternal(config: config, validateCertificateChain: true)
        } catch let error as XMPPError {
            if case .startTLSFailed = error {
                logger.log(.warn, category: "XMPP", "Strikte Zertifikatsprüfung fehlgeschlagen (\(error.localizedDescription)) – wiederhole TLS-Handshake analog QXmpp/onSSLErrors.")
                return try await connectInternal(config: config, validateCertificateChain: false)
            }
            if case .connectionFailed(let msg) = error, msg.lowercased().contains("ssl") || msg.lowercased().contains("cert") || msg.lowercased().contains("trust") {
                logger.log(.warn, category: "XMPP", "TLS-Vertrauensfehler (\(msg)) – wiederhole TLS-Handshake analog QXmpp/onSSLErrors.")
                return try await connectInternal(config: config, validateCertificateChain: false)
            }
            throw error
        }
    }

    private func connectInternal(config: SMARTBackendConfig, validateCertificateChain: Bool) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: XMPPError.connectionFailed("Client freigegeben"))
                    return
                }
                do {
                    let jid = try self.performBlockingConnect(config: config, validateCertificateChain: validateCertificateChain)
                    continuation.resume(returning: jid)
                } catch {
                    self.disconnectSync()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func performBlockingConnect(config: SMARTBackendConfig, validateCertificateChain: Bool) throws -> String {
        disconnectSync()
        self.activeConfig = config
        self.rawDataBuffer.removeAll()

        let host = config.xmppHost
        let domain = config.xmppDomain.isEmpty ? host : config.xmppDomain
        let port = config.xmppPort
        let username = config.xmppNode
        let password = config.xmppPassword
        let resource = "X/{\(UUID().uuidString.uppercased())}"

        logger.log(.info, category: "XMPP", "Verbinde TCP mit \(host):\(port) (Node=\(username), validateTLS=\(validateCertificateChain))…")

        var readCF: Unmanaged<CFReadStream>?
        var writeCF: Unmanaged<CFWriteStream>?
        CFStreamCreatePairWithSocketToHost(kCFAllocatorDefault, host as CFString, UInt32(port), &readCF, &writeCF)

        guard let inStream = readCF?.takeRetainedValue() as InputStream?,
              let outStream = writeCF?.takeRetainedValue() as OutputStream? else {
            throw XMPPError.connectionFailed("CFStream-Paar konnte nicht für \(host):\(port) erzeugt werden")
        }

        self.inputStream = inStream
        self.outputStream = outStream
        inStream.open()
        outStream.open()

        try waitForStreamOpen(inStream, outStream, timeout: 6.0)

        // Step 1: Initial XMPP stream open
        let openStreamXML = "<?xml version='1.0'?><stream:stream to='\(Self.xmlEscape(domain))' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' version='1.0'>"
        try sendRawString(openStreamXML)
        let features1 = try readUntilConsuming(matchingAny: ["</stream:features>"], timeout: 6.0)
        logger.log(.debug, category: "XMPP", "Initial Features: \(features1)")

        guard features1.contains("starttls") else {
            throw XMPPError.startTLSFailed("Server bietet kein <starttls/> an.")
        }

        // Step 2: Send <starttls/> and wait for <proceed/>
        try sendRawString("<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>")
        let proceedResp = try readUntilConsuming(matchingAny: ["<proceed", "</failure>", "<failure/>"], timeout: 6.0)
        if proceedResp.contains("<failure") || !proceedResp.contains("<proceed") {
            throw XMPPError.startTLSFailed("Kein <proceed/> erhalten: \(proceedResp)")
        }

        // Step 3: Upgrade streams in-place to TLS
        rawDataBuffer.removeAll()
        var sslSettings: [String: Any] = [
            kCFStreamSSLPeerName as String: domain
        ]
        if !validateCertificateChain {
            sslSettings[kCFStreamSSLValidatesCertificateChain as String] = false
        }

        let inLevelSet = inStream.setProperty(StreamSocketSecurityLevel.negotiatedSSL, forKey: .socketSecurityLevelKey)
        let outLevelSet = outStream.setProperty(StreamSocketSecurityLevel.negotiatedSSL, forKey: .socketSecurityLevelKey)
        let inSSLSet = inStream.setProperty(sslSettings, forKey: kCFStreamPropertySSLSettings as Stream.PropertyKey)
        let outSSLSet = outStream.setProperty(sslSettings, forKey: kCFStreamPropertySSLSettings as Stream.PropertyKey)

        if !(inLevelSet && outLevelSet && inSSLSet && outSSLSet) {
            throw XMPPError.startTLSFailed("TLS-Upgrade auf CFStream fehlgeschlagen.")
        }

        // Step 4: Re-open stream over TLS
        try sendRawString(openStreamXML)
        let features2 = try readUntilConsuming(matchingAny: ["</stream:features>"], timeout: 6.0)
        logger.log(.debug, category: "XMPP", "Post-TLS Features: \(features2)")

        // Step 5: SASL PLAIN
        let authRaw = "\u{0}\(username)\u{0}\(password)"
        let authBase64 = Data(authRaw.utf8).base64EncodedString()
        try sendRawString("<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='PLAIN'>\(authBase64)</auth>")
        let authResp = try readUntilConsuming(matchingAny: ["<success", "</failure>", "<failure/>"], timeout: 6.0)
        // Note: ejabberd sends "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>"
        if authResp.contains("failure") {
            throw XMPPError.authenticationFailed("SASL PLAIN abgelehnt: \(authResp)")
        }
        logger.log(.info, category: "XMPP", "SASL PLAIN erfolgreich authentifiziert als \(username)@\(domain).")

        // Step 6: Re-open stream post-auth
        try sendRawString(openStreamXML)
        let features3 = try readUntilConsuming(matchingAny: ["</stream:features>"], timeout: 6.0)
        logger.log(.debug, category: "XMPP", "Post-Auth Features: \(features3)")

        // Step 7: Resource bind
        let bindID = "bind_\(UUID().uuidString.prefix(8))"
        try sendRawString("<iq type='set' id='\(bindID)'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>\(Self.xmlEscape(resource))</resource></bind></iq>")
        let bindIQ = try readUntilCompleteIQ(expectedId: bindID, timeout: 6.0)
        guard let parsedJID = Self.extractTagValue(tag: "jid", from: bindIQ), !parsedJID.isEmpty else {
            throw XMPPError.bindFailed("Kein gebundener <jid> in Server-Antwort: \(bindIQ)")
        }

        stateLock.withLock {
            self.boundFullJID = parsedJID
            self.isConnectedFlag = true
        }

        // Step 8: Optional session stanza + presence
        if features3.contains("urn:ietf:params:xml:ns:xmpp-session") {
            let sessID = "sess_\(UUID().uuidString.prefix(8))"
            try sendRawString("<iq type='set' id='\(sessID)'><session xmlns='urn:ietf:params:xml:ns:xmpp-session'/></iq>")
            _ = try? readUntilCompleteIQ(expectedId: sessID, timeout: 3.0)
        }
        try? sendRawString("<presence/>")

        logger.log(.info, category: "XMPP", "XMPP verbunden & gebunden als \(parsedJID)")
        return parsedJID
    }

    // MARK: - Meeting ID Resolution (`RequestReceiverJidIq`)

    public func requestReceiverJid(meetingID: String) async throws -> ReceiverJidResponse {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: XMPPError.connectionFailed("Client freigegeben"))
                    return
                }
                do {
                    let result = try self.performBlockingRequestReceiverJid(meetingID: meetingID)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func performBlockingRequestReceiverJid(meetingID: String) throws -> ReceiverJidResponse {
        guard isConnectedFlag, let config = activeConfig else {
            throw XMPPError.connectionFailed("XMPP nicht verbunden.")
        }
        let domain = config.xmppDomain.isEmpty ? config.xmppHost : config.xmppDomain
        let fullJID = boundJID
        let toJID = "meetings.swoodle.service.\(domain)"
        let reqID = "req_\(UUID().uuidString.prefix(8))"
        let ts = Int64(Date().timeIntervalSince1970 * 1000.0)

        let iq = "<iq type='get' id='\(reqID)' from='\(Self.xmlEscape(fullJID))' to='\(Self.xmlEscape(toJID))'>"
            + "<meetings xmlns='https://www.swoopit.com/ns/meetings' ts='\(ts)'>"
            + "<request-receiver-jid meeting-id='\(Self.xmlEscape(meetingID))' api-version='1.0'/>"
            + "</meetings></iq>"

        logger.log(.info, category: "XMPP", "Sende RequestReceiverJidIq für Sitzung '\(meetingID)' an \(toJID)…")
        try sendRawString(iq)

        let responseIQ = try readUntilCompleteIQ(expectedId: reqID, timeout: 8.0)
        logger.log(.debug, category: "XMPP", "ReceiverJidIq Rohantwort: \(responseIQ)")
        return try Self.parseReceiverJidResponse(xml: responseIQ)
    }

    // MARK: - XMPP Fallback Signaling Mode

    /// Starts background listening for incoming `<iq ...><montage-signaling ...>` stanzas and server pings.
    public func startListening(
        onSignalingMessage: @escaping @Sendable ([String: Any]) -> Void,
        onDisconnected: @escaping @Sendable (String) -> Void
    ) {
        stateLock.withLock {
            if isListeningFlag { return }
            isListeningFlag = true
            listeningCancelFlag = false
        }

        ioQueue.async { [weak self] in
            guard let self else { return }
            var lastKeepalive = Date()

            while true {
                let shouldStop = self.stateLock.withLock { self.listeningCancelFlag || !self.isConnectedFlag }
                if shouldStop { break }

                do {
                    if let chunk = try self.readAvailableNonBlocking(waitMs: 50), !chunk.isEmpty {
                        self.rawDataBuffer.append(chunk)
                        self.drainCompleteStanzasInBuffer(onSignalingMessage: onSignalingMessage)
                    }
                    if Date().timeIntervalSince(lastKeepalive) >= 25.0 {
                        try self.sendRawString(" ")
                        lastKeepalive = Date()
                    }
                } catch {
                    let wasCancelled = self.stateLock.withLock { self.listeningCancelFlag }
                    if !wasCancelled {
                        self.logger.log(.warn, category: "XMPP", "XMPP Listen-Loop beendet: \(error.localizedDescription)")
                        onDisconnected(error.localizedDescription)
                    }
                    break
                }
            }

            self.stateLock.withLock {
                self.isListeningFlag = false
            }
        }
    }

    public func sendMontageSignalingJSON(_ json: [String: Any], to receiverJID: String, clientUID: String) async throws {
        let iqXML = try Self.buildMontageSignalingIQ(json: json, fromFullJID: boundJID, toReceiverJID: receiverJID, clientUID: clientUID)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ioQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: XMPPError.connectionFailed("Client freigegeben"))
                    return
                }
                do {
                    try self.sendRawString(iqXML)
                    self.logger.log(.debug, category: "XMPP-TX", iqXML)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func disconnect() {
        stateLock.withLock {
            listeningCancelFlag = true
            isConnectedFlag = false
        }
        ioQueue.async { [weak self] in
            self?.disconnectSync()
        }
    }

    private func disconnectSync() {
        stateLock.withLock {
            listeningCancelFlag = true
            isConnectedFlag = false
            boundFullJID = ""
        }
        if let out = outputStream, out.streamStatus == .open {
            let bye = Array("</stream:stream>".utf8)
            _ = bye.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    return out.write(base, maxLength: bye.count)
                }
                return 0
            }
        }
        inputStream?.close()
        outputStream?.close()
        inputStream = nil
        outputStream = nil
        rawDataBuffer.removeAll()
    }

    // MARK: - Low-Level Stream Helpers

    private func waitForStreamOpen(_ inStream: InputStream, _ outStream: OutputStream, timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let inStatus = inStream.streamStatus
            let outStatus = outStream.streamStatus
            if inStatus == .error {
                throw XMPPError.connectionFailed(inStream.streamError?.localizedDescription ?? "InputStream Fehler")
            }
            if outStatus == .error {
                throw XMPPError.connectionFailed(outStream.streamError?.localizedDescription ?? "OutputStream Fehler")
            }
            if inStatus == .open && outStatus == .open {
                return
            }
            Thread.sleep(forTimeInterval: 0.015)
        }
        throw XMPPError.timeout
    }

    private func sendRawString(_ text: String) throws {
        guard let out = outputStream else {
            throw XMPPError.connectionFailed("OutputStream nicht initialisiert")
        }
        let bytes = Array(text.utf8)
        var offset = 0
        let deadline = Date().addingTimeInterval(5.0)
        while offset < bytes.count {
            if out.streamStatus == .error || out.streamStatus == .closed {
                throw XMPPError.connectionFailed(out.streamError?.localizedDescription ?? "OutputStream geschlossen")
            }
            let written = bytes.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                return out.write(base.advanced(by: offset), maxLength: bytes.count - offset)
            }
            if written < 0 {
                let errDesc = out.streamError?.localizedDescription ?? "Schreibfehler"
                if errDesc.lowercased().contains("ssl") || errDesc.lowercased().contains("trust") || errDesc.lowercased().contains("cert") {
                    throw XMPPError.startTLSFailed(errDesc)
                }
                throw XMPPError.connectionFailed(errDesc)
            } else if written == 0 {
                if Date() >= deadline {
                    throw XMPPError.timeout
                }
                Thread.sleep(forTimeInterval: 0.01)
            } else {
                offset += written
            }
        }
    }

    private func readAvailableNonBlocking(waitMs: Int) throws -> Data? {
        guard let inStream = inputStream else {
            throw XMPPError.connectionFailed("InputStream nicht initialisiert")
        }
        if inStream.streamStatus == .error {
            let errDesc = inStream.streamError?.localizedDescription ?? "Lesefehler"
            if errDesc.lowercased().contains("ssl") || errDesc.lowercased().contains("trust") || errDesc.lowercased().contains("cert") {
                throw XMPPError.startTLSFailed(errDesc)
            }
            throw XMPPError.connectionFailed(errDesc)
        }
        if inStream.streamStatus == .atEnd || inStream.streamStatus == .closed {
            throw XMPPError.connectionFailed("Verbindung vom Server geschlossen (EOF)")
        }

        // Wait briefly for bytes to arrive if none queued yet
        if !inStream.hasBytesAvailable {
            Thread.sleep(forTimeInterval: Double(waitMs) / 1000.0)
            if inStream.streamStatus == .error {
                let errDesc = inStream.streamError?.localizedDescription ?? "Lesefehler"
                if errDesc.lowercased().contains("ssl") || errDesc.lowercased().contains("trust") || errDesc.lowercased().contains("cert") {
                    throw XMPPError.startTLSFailed(errDesc)
                }
                throw XMPPError.connectionFailed(errDesc)
            }
            if !inStream.hasBytesAvailable {
                return nil
            }
        }

        var temp = [UInt8](repeating: 0, count: 8192)
        let count = inStream.read(&temp, maxLength: temp.count)
        if count < 0 {
            let errDesc = inStream.streamError?.localizedDescription ?? "Read < 0"
            if errDesc.lowercased().contains("ssl") || errDesc.lowercased().contains("trust") || errDesc.lowercased().contains("cert") {
                throw XMPPError.startTLSFailed(errDesc)
            }
            throw XMPPError.connectionFailed(errDesc)
        }
        if count == 0 {
            return nil
        }
        return Data(temp[0..<count])
    }

    private func readUntilConsuming(matchingAny markers: [String], timeout: TimeInterval) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let currentText = String(decoding: rawDataBuffer, as: UTF8.self)
            for marker in markers {
                if let range = currentText.range(of: marker) {
                    var consumeUpperBound = range.upperBound
                    if !marker.hasSuffix(">") {
                        guard let gtRange = currentText[range.upperBound...].range(of: ">") else {
                            continue // Wait until closing '>' of tag has arrived
                        }
                        consumeUpperBound = gtRange.upperBound
                    }
                    let consumedString = String(currentText[..<consumeUpperBound])
                    let remainingString = String(currentText[consumeUpperBound...])
                    rawDataBuffer = Data(remainingString.utf8)
                    return consumedString
                }
            }

            if let chunk = try readAvailableNonBlocking(waitMs: 25) {
                rawDataBuffer.append(chunk)
            }
        }
        throw XMPPError.timeout
    }

    private func readUntilCompleteIQ(expectedId: String, timeout: TimeInterval) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let currentText = String(decoding: rawDataBuffer, as: UTF8.self)
            if let iqStart = Self.findIQStart(id: expectedId, in: currentText) {
                if let endRange = currentText[iqStart...].range(of: "</iq>") {
                    let iqStanza = String(currentText[iqStart..<endRange.upperBound])
                    let remainder = String(currentText[endRange.upperBound...])
                    rawDataBuffer = Data(remainder.utf8)
                    return iqStanza
                }
                if let selfClosing = Self.findSelfClosingTagEnd(startingAt: iqStart, tagName: "iq", in: currentText) {
                    let iqStanza = String(currentText[iqStart..<selfClosing])
                    let remainder = String(currentText[selfClosing...])
                    rawDataBuffer = Data(remainder.utf8)
                    return iqStanza
                }
            }

            if let chunk = try readAvailableNonBlocking(waitMs: 25) {
                rawDataBuffer.append(chunk)
            }
        }
        throw XMPPError.timeout
    }

    private func drainCompleteStanzasInBuffer(onSignalingMessage: @escaping @Sendable ([String: Any]) -> Void) {
        var text = String(decoding: rawDataBuffer, as: UTF8.self)
        var consumedAny = false

        while let iqRange = text.range(of: "<iq") {
            let afterIQ = text[iqRange.lowerBound...]
            guard let endRange = afterIQ.range(of: "</iq>") else {
                // Check self-closing iq
                if let scEnd = Self.findSelfClosingTagEnd(startingAt: iqRange.lowerBound, tagName: "iq", in: text) {
                    let iqXML = String(text[iqRange.lowerBound..<scEnd])
                    handleIncomingBackgroundStanza(iqXML, onSignalingMessage: onSignalingMessage)
                    text = String(text[scEnd...])
                    consumedAny = true
                    continue
                }
                break
            }

            let iqXML = String(text[iqRange.lowerBound..<endRange.upperBound])
            handleIncomingBackgroundStanza(iqXML, onSignalingMessage: onSignalingMessage)
            text = String(text[endRange.upperBound...])
            consumedAny = true
        }

        if consumedAny {
            rawDataBuffer = Data(text.utf8)
        } else if rawDataBuffer.count > 262_144 {
            // Prevent unbounded growth on non-IQ noise
            rawDataBuffer.removeAll()
        }
    }

    private func handleIncomingBackgroundStanza(_ iqXML: String, onSignalingMessage: @escaping @Sendable ([String: Any]) -> Void) {
        logger.log(.debug, category: "XMPP-RX", iqXML)

        // Reply to XMPP ping automatically
        if iqXML.contains("urn:xmpp:ping"),
           let id = Self.extractAttribute("id", from: iqXML),
           let from = Self.extractAttribute("from", from: iqXML) {
            let pong = "<iq type='result' id='\(Self.xmlEscape(id))' from='\(Self.xmlEscape(boundJID))' to='\(Self.xmlEscape(from))'/>"
            try? sendRawString(pong)
            return
        }

        if iqXML.contains("montage-signaling"), let parsed = Self.parseMontageSignalingIQ(xml: iqXML) {
            // Acknowledge IQ receipt
            if let id = Self.extractAttribute("id", from: iqXML),
               let from = Self.extractAttribute("from", from: iqXML),
               !iqXML.contains("type='result'") && !iqXML.contains("type=\"result\"") {
                let ack = "<iq type='result' id='\(Self.xmlEscape(id))' from='\(Self.xmlEscape(boundJID))' to='\(Self.xmlEscape(from))'/>"
                try? sendRawString(ack)
            }
            onSignalingMessage(parsed)
        }
    }

    // MARK: - XML Parsing (`ReceiverJidIq` & `MontageSignalingIq`)

    public static func parseReceiverJidResponse(xml: String) throws -> ReceiverJidResponse {
        let delegate = ReceiverJidXMLParserDelegate()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = delegate
        guard parser.parse() else {
            throw XMPPError.parseError(parser.parserError?.localizedDescription ?? "Ungültiges XML in ReceiverJidIq")
        }

        if delegate.iqType == "error" || delegate.errorCode != 0 {
            let code = delegate.errorCode != 0 ? delegate.errorCode : 500
            let msg = delegate.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw XMPPError.meetingError(code: code, message: msg.isEmpty ? "Unbekannter Meeting-Fehler" : msg)
        }

        guard !delegate.receiverJID.isEmpty else {
            throw XMPPError.parseError("Kein <receiver-jid>-Element oder 'receiver-jid'-Attribut gefunden.")
        }

        return ReceiverJidResponse(
            meetingID: delegate.meetingID,
            meetingUUID: delegate.meetingUUID,
            receiverJID: delegate.receiverJID,
            status: delegate.status,
            branding: delegate.branding,
            services: delegate.services
        )
    }

    public static func parseMontageSignalingIQ(xml: String) -> [String: Any]? {
        let delegate = MontageSignalingXMLParserDelegate()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = delegate
        guard parser.parse(), !delegate.subject.isEmpty else { return nil }
        return delegate.resultJSON
    }

    public static func buildMontageSignalingIQ(
        json: [String: Any],
        fromFullJID: String,
        toReceiverJID: String,
        clientUID: String
    ) throws -> String {
        guard let subject = json["subject"] as? String else {
            throw XMPPError.parseError("Fehlendes 'subject' in Montage-Nachricht")
        }

        let iqID = "mtg_\(UUID().uuidString.prefix(8))"
        let ts = Int64(Date().timeIntervalSince1970 * 1000.0)
        let toAttr = (json["to"] as? String) ?? "admin-receiver"

        let innerXML: String
        switch subject {
        case "connect":
            let body = json["body"] as? [String: Any] ?? [:]
            let node = body["node"] as? [String: Any] ?? [:]
            let meetingID = (json["meetingId"] as? String) ?? ""
            let branding = (json["branding"] as? String) ?? "Smart"
            let name = (node["name"] as? String) ?? "Mac"
            let width = (node["width"] as? Int) ?? 1920
            let height = (node["height"] as? Int) ?? 1080
            let montageVersion = (node["montageVersion"] as? String) ?? "2.49.1"
            let touchback = (node["touchback-control"] as? Bool) ?? true ? "true" : "false"
            let mutedMic = (node["mutedMic"] as? Bool) ?? true ? "true" : "false"
            let mutedScreen = (node["mutedScreen"] as? Bool) ?? false ? "true" : "false"
            let reconnectAllow = (node["reconnect-allow"] as? Bool) ?? true ? "true" : "false"
            let previewAllow = (node["preview-screen-allow"] as? Bool) ?? true ? "true" : "false"
            let teacher = (node["teacher"] as? Int) ?? 0
            let connStatus = (node["connection-status"] as? Int) ?? 1

            innerXML = "<connect-to-meeting client-jid='\(xmlEscape(fromFullJID))' "
                + "meeting-id='\(xmlEscape(meetingID))' branding='\(xmlEscape(branding))' "
                + "name='\(xmlEscape(name))' width='\(width)' height='\(height)' "
                + "device-os='osx' device-type='desktop' montage-version='\(xmlEscape(montageVersion))' "
                + "screen-label='screen' audio-label='audio' camera-label='camera' "
                + "muted-screen='\(mutedScreen)' muted-mic='\(mutedMic)' "
                + "touchback-control='\(touchback)' connection-status='\(connStatus)' "
                + "reconnect-allow='\(reconnectAllow)' preview-screen-allow='\(previewAllow)' "
                + "teacher='\(teacher)' rotate='0'/>"

        case "disconnect":
            innerXML = "<disconnect-from-meeting/>"

        case "call-up":
            let callId = (json["callId"] as? String) ?? ""
            innerXML = "<call-up call-id='\(xmlEscape(callId))'/>"

        case "accept-call":
            let callId = (json["callId"] as? String) ?? ""
            innerXML = "<accept-call call-id='\(xmlEscape(callId))'/>"

        case "hang-up":
            let callId = (json["callId"] as? String) ?? ""
            innerXML = "<hang-up call-id='\(xmlEscape(callId))'/>"

        case "negotiating":
            let negType = (json["type"] as? String) ?? ""
            let callId = (json["callId"] as? String) ?? ""
            if negType == "candidate" {
                let sdpMid = (json["id"] as? String) ?? "0"
                let sdpMLineIndex = (json["label"] as? Int) ?? 0
                let cand = (json["candidate"] as? String) ?? ""
                innerXML = "<webrtc-negotiation type='candidate' call-id='\(xmlEscape(callId))' "
                    + "sdp-m-id='\(xmlEscape(sdpMid))' sdp-m-line-index='\(sdpMLineIndex)'>"
                    + "\(xmlEscape(cand))</webrtc-negotiation>"
            } else {
                let sdp = (json["sdp"] as? String) ?? ""
                innerXML = "<webrtc-negotiation type='\(xmlEscape(negType))' call-id='\(xmlEscape(callId))'>"
                    + "\(xmlEscape(sdp))</webrtc-negotiation>"
            }

        case "track-uuid":
            let callId = (json["callId"] as? String) ?? ""
            let trackId = (json["trackId"] as? String) ?? "screen"
            let uuid = (json["uuid"] as? String) ?? ""
            let mediaStreamId = (json["mediaStreamId"] as? String) ?? ""
            innerXML = "<track-uuid call-id='\(xmlEscape(callId))' track-id='\(xmlEscape(trackId))' "
                + "uuid='\(xmlEscape(uuid))' mediaStream-id='\(xmlEscape(mediaStreamId))'/>"

        case "active-display-change":
            let activate = (json["activate"] as? Bool) ?? true
            let target = (json["target"] as? String) ?? clientUID
            innerXML = "<active-display target='\(xmlEscape(target))' activate='\(activate ? "true" : "false")'/>"

        default:
            let data = try JSONSerialization.data(withJSONObject: json)
            let b64 = data.base64EncodedString()
            innerXML = "<\(xmlEscape(subject)) payload='\(b64)'/>"
        }

        return "<iq type='set' id='\(iqID)' from='\(xmlEscape(fromFullJID))' to='\(xmlEscape(toReceiverJID))'>"
            + "<montage-signaling xmlns='https://www.swoopit.com/ns/montage-signaling' ts='\(ts)' "
            + "from='\(xmlEscape(clientUID))' to='\(xmlEscape(toAttr))' source='\(xmlEscape(clientUID))'>"
            + innerXML
            + "</montage-signaling></iq>"
    }

    // MARK: - String Utilities

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "'", with: "&apos;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func extractTagValue(tag: String, from xml: String) -> String? {
        guard let open = xml.range(of: "<\(tag)>"),
              let close = xml.range(of: "</\(tag)>", range: open.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[open.upperBound..<close.lowerBound])
    }

    private static func extractAttribute(_ name: String, from xml: String) -> String? {
        for quote in ["'", "\""] {
            let prefix = "\(name)=\(quote)"
            if let r = xml.range(of: prefix),
               let end = xml.range(of: quote, range: r.upperBound..<xml.endIndex) {
                return String(xml[r.upperBound..<end.lowerBound])
            }
        }
        return nil
    }

    private static func findIQStart(id: String, in text: String) -> String.Index? {
        for needle in ["id='\(id)'", "id=\"\(id)\""] {
            if let idRange = text.range(of: needle) {
                if let ltRange = text[..<idRange.lowerBound].range(of: "<iq", options: .backwards) {
                    return ltRange.lowerBound
                }
            }
        }
        return nil
    }

    private static func findSelfClosingTagEnd(startingAt start: String.Index, tagName: String, in text: String) -> String.Index? {
        guard let closeBracket = text[start...].range(of: ">") else { return nil }
        let header = text[start..<closeBracket.upperBound]
        if header.hasSuffix("/>") {
            return closeBracket.upperBound
        }
        return nil
    }
}

// MARK: - XMLParser Delegates

private final class ReceiverJidXMLParserDelegate: NSObject, XMLParserDelegate {
    var iqType: String = ""
    var errorCode: Int = 0
    var errorText: String = ""
    var meetingID: String = ""
    var meetingUUID: String = ""
    var receiverJID: String = ""
    var status: String = ""
    var branding: String = ""
    var services: [XMPPServiceDefinition] = []

    private var insideErrorMeetings: Bool = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        switch elementName {
        case "iq":
            iqType = attributeDict["type"] ?? ""
        case "error":
            if let codeStr = attributeDict["code"], let code = Int(codeStr) {
                errorCode = code
            }
        case "meetings":
            if attributeDict["type"] == "error" || iqType == "error" || errorCode != 0 {
                insideErrorMeetings = true
            }
        case "receiver-jid":
            meetingID = attributeDict["meeting-id"] ?? ""
            meetingUUID = attributeDict["meeting-unique-id"] ?? ""
            receiverJID = attributeDict["receiver-jid"] ?? ""
            status = attributeDict["status"] ?? ""
            branding = attributeDict["branding"] ?? ""
        case "service":
            let name = attributeDict["name"] ?? ""
            let host = attributeDict["host"] ?? ""
            let port = UInt16(attributeDict["port"] ?? "8443") ?? 8443
            if !host.isEmpty {
                services.append(XMPPServiceDefinition(name: name, host: host, port: port))
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideErrorMeetings {
            errorText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "meetings" {
            insideErrorMeetings = false
        }
    }
}

private final class MontageSignalingXMLParserDelegate: NSObject, XMLParserDelegate {
    var subject: String = ""
    var resultJSON: [String: Any] = [:]
    private var currentElement: String = ""
    private var capturedText: String = ""
    private var nodes: [[String: Any]] = []

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        currentElement = elementName
        switch elementName {
        case "montage-signaling":
            if let from = attributeDict["from"] { resultJSON["from"] = from }
            if let to = attributeDict["to"] { resultJSON["to"] = to }
            if let source = attributeDict["source"] { resultJSON["source"] = source }

        case "connected-to-meeting":
            subject = "connected_to_montage"
            resultJSON["subject"] = "connected_to_montage"
            if let muuid = attributeDict["meeting-unique-id"] { resultJSON["meeting-unique-id"] = muuid }
            if let maxU = attributeDict["max-users"], let val = Int(maxU) { resultJSON["maxUsers"] = val }
            if let maxGrid = attributeDict["max-users-grid-view"], let val = Int(maxGrid) { resultJSON["maxUsersGridView"] = val }
            if let mod = attributeDict["moderator-mode"] { resultJSON["moderatorMode"] = (mod == "true" || mod == "1") }
            if let wb = attributeDict["whiteboard-allow"] { resultJSON["whiteBoardAllow"] = (wb == "true" || wb == "1") }
            if let rc = attributeDict["remote-control-allow"] { resultJSON["remoteControlAllow"] = (rc == "true" || rc == "1") }
            if let fs = attributeDict["file-share-allow"] { resultJSON["fileShareAllow"] = (fs == "true" || fs == "1") }

        case "user":
            var nodeDict: [String: Any] = [:]
            if let uid = attributeDict["client-uid"] ?? attributeDict["uid"] { nodeDict["uid"] = uid }
            if let name = attributeDict["name"] { nodeDict["name"] = name }
            if let os = attributeDict["device-os"] { nodeDict["deviceOS"] = os }
            if let dt = attributeDict["device-type"] { nodeDict["deviceType"] = dt }
            nodes.append(nodeDict)

        case "connection-refused":
            subject = "connection-refused"
            resultJSON["subject"] = "connection-refused"
            resultJSON["reason"] = attributeDict["reason"] ?? "connection_refused"

        case "disconnect-from-meeting":
            subject = "receiver-disconnect"
            resultJSON["subject"] = "receiver-disconnect"

        case "call-up":
            subject = "call-up"
            resultJSON["subject"] = "call-up"
            if let callId = attributeDict["call-id"] { resultJSON["callId"] = callId }

        case "accept-call":
            subject = "accept-call"
            resultJSON["subject"] = "accept-call"
            if let callId = attributeDict["call-id"] { resultJSON["callId"] = callId }

        case "hang-up":
            subject = "hang-up"
            resultJSON["subject"] = "hang-up"
            if let callId = attributeDict["call-id"] { resultJSON["callId"] = callId }

        case "webrtc-negotiation":
            subject = "negotiating"
            resultJSON["subject"] = "negotiating"
            resultJSON["type"] = attributeDict["type"] ?? ""
            if let callId = attributeDict["call-id"] { resultJSON["callId"] = callId }
            if let sdpMid = attributeDict["sdp-m-id"] { resultJSON["id"] = sdpMid }
            if let idx = attributeDict["sdp-m-line-index"], let intIdx = Int(idx) { resultJSON["label"] = intIdx }
            capturedText = ""

        case "track-uuid":
            subject = "track-uuid"
            resultJSON["subject"] = "track-uuid"
            if let callId = attributeDict["call-id"] { resultJSON["callId"] = callId }
            if let trackId = attributeDict["track-id"] { resultJSON["trackId"] = trackId }
            if let uuid = attributeDict["uuid"] { resultJSON["uuid"] = uuid }
            if let msId = attributeDict["mediaStream-id"] { resultJSON["mediaStreamId"] = msId }

        case "active-display", "show-active-display":
            subject = "active-display-update"
            resultJSON["subject"] = "active-display-update"

        case "presentation":
            subject = "presentation"
            resultJSON["subject"] = "presentation"

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentElement == "webrtc-negotiation" {
            capturedText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "webrtc-negotiation" {
            let negType = resultJSON["type"] as? String ?? ""
            if negType == "candidate" {
                resultJSON["candidate"] = capturedText.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                resultJSON["sdp"] = capturedText
            }
            capturedText = ""
        } else if elementName == "connected-to-meeting", !nodes.isEmpty {
            resultJSON["nodes"] = nodes
        }
        currentElement = ""
    }
}
