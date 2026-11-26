import Foundation
import CoreVideo
import CoreMedia
import WebRTC

/// Native Apple Silicon (`arm64`) WebRTC peer manager built on `WebRTC.framework` (M158)
/// replicating `dnrtc::Call` / `dnrtc::Peer` from `SMARTMirrorApp`.
public final class WebRTCManager: NSObject, @unchecked Sendable {

    private static let sslInitialized: Bool = {
        RTCInitializeSSL()
    }()

    private let logger = FileLogger.shared
    private let stateLock = NSLock()
    private let signalingQueue = DispatchQueue(label: "com.smarttech.smartmirrorapp.native.webrtc", qos: .userInitiated)

    private let factory: RTCPeerConnectionFactory
    private var iceServers: [RTCIceServer] = [
        RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"])
    ]

    private var peerConnection: RTCPeerConnection?
    private var videoSource: RTCVideoSource?
    private var videoCapturer: RTCVideoCapturer?
    private var videoTrack: RTCVideoTrack?
    private var videoSender: RTCRtpSender?
    private var dataChannel: RTCDataChannel?

    private var activeCallId: String?
    private var activeStreamId: String = "screen-stream"
    private var targetResolution: StreamingResolution = .p1080
    private var targetFPS: Int = 60
    private var pendingRemoteCandidates: [RTCIceCandidate] = []
    private var hasSentTrackUuid: Bool = false
    private var pushedFrameCount: Int = 0

    // MARK: - Helpers (`DNRTCSignalingImp` & `dnrtc::Peer`)

    /// `DNRTCSignalingImp` serializes `callId` with `QUuid::toString(QUuid::WithoutBraces)` (lowercase hyphenated UUID without `{}`).
    public static func normalizeCallId(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "{}").union(.whitespacesAndNewlines))
            .lowercased()
    }

    /// Mirrors `dnrtc::Peer::preferredCodec` + `dnrtc::Peer::setMaxBitrate`:
    /// prioritizes `H264` payload types on the `m=video` line and sets `b=AS:<maxBitrateKbps>` in the video media section.
    public static func optimizeSDPForSMARTBoard(_ sdp: String, maxBitrateKbps: Int) -> String {
        let usesCRLF = sdp.contains("\r\n")
        let separator = usesCRLF ? "\r\n" : "\n"
        var lines = sdp.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let hadTrailingNewline = lines.last == ""
        if hadTrailingNewline {
            lines.removeLast()
        }

        guard let videoLineIdx = lines.firstIndex(where: { $0.hasPrefix("m=video ") }) else {
            return sdp
        }
        let videoSectionEnd = lines[(videoLineIdx + 1)...].firstIndex(where: { $0.hasPrefix("m=") }) ?? lines.count

        // Collect all H264 payload types in the m=video section
        var h264PayloadTypes: [String] = []
        for idx in (videoLineIdx + 1)..<videoSectionEnd {
            let line = lines[idx]
            if line.hasPrefix("a=rtpmap:") {
                let afterPrefix = line.dropFirst("a=rtpmap:".count)
                let parts = afterPrefix.split(separator: " ", maxSplits: 1)
                if parts.count == 2 && parts[1].uppercased().hasPrefix("H264/") {
                    h264PayloadTypes.append(String(parts[0]))
                }
            }
        }

        // Reorder m=video payload types so H264 appears first while keeping relative order of others
        if !h264PayloadTypes.isEmpty {
            let videoParts = lines[videoLineIdx].split(separator: " ").map(String.init)
            if videoParts.count > 3 {
                let header = Array(videoParts[0..<3])
                let payloadTypes = Array(videoParts[3...])
                let h264Set = Set(h264PayloadTypes)
                let prioritized = payloadTypes.filter { h264Set.contains($0) }
                let remaining = payloadTypes.filter { !h264Set.contains($0) }
                lines[videoLineIdx] = (header + prioritized + remaining).joined(separator: " ")
            }
        }

        // Set or replace b=AS:<maxBitrateKbps> inside the video section
        let bitrateLine = "b=AS:\(maxBitrateKbps)"
        if let existingBitrateIdx = ((videoLineIdx + 1)..<videoSectionEnd).first(where: { lines[$0].hasPrefix("b=AS:") }) {
            lines[existingBitrateIdx] = bitrateLine
        } else if let cLineIdx = ((videoLineIdx + 1)..<videoSectionEnd).first(where: { lines[$0].hasPrefix("c=") }) {
            lines.insert(bitrateLine, at: cLineIdx + 1)
        } else {
            lines.insert(bitrateLine, at: videoLineIdx + 1)
        }

        var result = lines.joined(separator: separator)
        if hadTrailingNewline {
            result += separator
        }
        return result
    }

    private func maxBitrateKbps(for resolution: StreamingResolution) -> Int {
        switch resolution {
        case .p720: return 2500
        case .p1080: return 4044
        case .p4K: return 8000
        }
    }

    // MARK: - Signaling Callbacks (wired by SignalingClient)

    public var onSendCallUp: (@Sendable (String) -> Void)?
    public var onSendAcceptCall: (@Sendable (String) -> Void)?
    public var onSendHangUp: (@Sendable (String) -> Void)?
    public var onSendSDP: (@Sendable (String, String, String) -> Void)? // callId, type ("offer"/"answer"), sdp
    public var onSendIceCandidate: (@Sendable (String, String, Int32, String) -> Void)? // callId, sdpMid, mLineIndex, candidate
    public var onSendTrackUuid: (@Sendable (String, String, String, String) -> Void)? // callId, trackId ("screen"), uuid, mediaStreamId
    public var onConnectionStateChanged: (@Sendable (String) -> Void)?

    public override init() {
        _ = Self.sslInitialized
        let encoderFactory = RTCDefaultVideoEncoderFactory()
        let decoderFactory = RTCDefaultVideoDecoderFactory()
        self.factory = RTCPeerConnectionFactory(encoderFactory: encoderFactory, decoderFactory: decoderFactory)
        super.init()
        logger.log(.info, category: "WebRTC", "RTCPeerConnectionFactory initialisiert (Hardware VideoToolbox H.264/Encoder aktiv).")
    }

    public func configureIceServers(_ servers: [RTCIceServer]) {
        stateLock.withLock {
            if !servers.isEmpty {
                self.iceServers = servers
            }
        }
        logger.log(.info, category: "WebRTC", "\(servers.count) ICE/STUN/TURN-Server konfiguriert.")
    }

    /// Starts an outgoing screen share call (`Call::callUp`), prepares `RTCPeerConnection` + `RTCVideoTrack`,
    /// and emits `onSendCallUp(normalizedCallId)`.
    public func startOutgoingCall(callId: String, resolution: StreamingResolution, fps: Int) {
        let normalizedId = Self.normalizeCallId(callId)
        signalingQueue.async { [weak self] in
            guard let self else { return }
            self.cleanupPeerConnectionLocked()

            self.stateLock.withLock {
                self.activeCallId = normalizedId
                self.activeStreamId = "{\(UUID().uuidString.lowercased())}"
                self.targetResolution = resolution
                self.targetFPS = fps
                self.hasSentTrackUuid = false
                self.pushedFrameCount = 0
                self.pendingRemoteCandidates.removeAll()
            }

            guard self.setupPeerConnectionLocked(resolution: resolution, fps: fps) else {
                self.logger.log(.error, category: "WebRTC", "RTCPeerConnection konnte für Call \(normalizedId) nicht erstellt werden.")
                return
            }

            self.logger.log(.info, category: "WebRTC", "Starte ausgehenden Call \(normalizedId) (\(resolution.width)x\(resolution.height) @ \(fps) FPS) -> sende call-up")
            self.onSendCallUp?(normalizedId)
        }
    }

    /// Invoked when the SMART Board receiver answers `call-up` with `accept-call`.
    /// Creates an SDP Offer, optimizes H.264/bitrate, applies local description, and sends `track-uuid` + `negotiating(offer)`.
    public func handleAcceptCall(callId: String) {
        let normalizedId = Self.normalizeCallId(callId)
        signalingQueue.async { [weak self] in
            guard let self else { return }
            let (currentCall, resolution) = self.stateLock.withLock { (self.activeCallId, self.targetResolution) }
            if let currentCall, Self.normalizeCallId(currentCall) != normalizedId {
                self.logger.log(.warn, category: "WebRTC", "accept-call für fremde Call-ID \(normalizedId) ignoriert (aktiv: \(currentCall))")
                return
            }

            guard let pc = self.stateLock.withLock({ self.peerConnection }) else {
                self.logger.log(.warn, category: "WebRTC", "accept-call erhalten, aber PeerConnection ist nil")
                return
            }

            self.logger.log(.info, category: "WebRTC", "accept-call erhalten für \(normalizedId) -> erzeuge SDP Offer")
            let constraints = RTCMediaConstraints(
                mandatoryConstraints: [
                    kRTCMediaConstraintsOfferToReceiveAudio: kRTCMediaConstraintsValueFalse,
                    kRTCMediaConstraintsOfferToReceiveVideo: kRTCMediaConstraintsValueFalse
                ],
                optionalConstraints: nil
            )

            pc.offer(for: constraints) { [weak self] sdp, error in
                guard let self else { return }
                if let error {
                    self.logger.log(.error, category: "WebRTC", "offer(for:) fehlgeschlagen: \(error.localizedDescription)")
                    return
                }
                guard let sdp else { return }

                let bitrate = self.maxBitrateKbps(for: resolution)
                let optimizedSDPString = Self.optimizeSDPForSMARTBoard(sdp.sdp, maxBitrateKbps: bitrate)
                let finalOffer = RTCSessionDescription(type: .offer, sdp: optimizedSDPString)

                pc.setLocalDescription(finalOffer) { [weak self] setErr in
                    guard let self else { return }
                    if let setErr {
                        self.logger.log(.error, category: "WebRTC", "setLocalDescription(offer) fehlgeschlagen: \(setErr.localizedDescription)")
                        return
                    }
                    self.emitTrackUuidIfNeeded(callId: normalizedId)
                    self.logger.log(.info, category: "WebRTC", "Sende SDP Offer für Call \(normalizedId) (\(finalOffer.sdp.count) Bytes, H264 + b=AS:\(bitrate))")
                    self.onSendSDP?(normalizedId, "offer", finalOffer.sdp)
                }
            }
        }
    }

    /// Handles an incoming `call-up` from the receiver by ensuring the PeerConnection is prepared and sending `accept-call`.
    public func handleIncomingCallUp(callId: String, resolution: StreamingResolution, fps: Int) {
        let normalizedId = Self.normalizeCallId(callId)
        signalingQueue.async { [weak self] in
            guard let self else { return }
            let existingPC = self.stateLock.withLock { self.peerConnection }
            if existingPC == nil {
                self.stateLock.withLock {
                    self.activeCallId = normalizedId
                    self.activeStreamId = "{\(UUID().uuidString.lowercased())}"
                    self.targetResolution = resolution
                    self.targetFPS = fps
                    self.hasSentTrackUuid = false
                    self.pushedFrameCount = 0
                    self.pendingRemoteCandidates.removeAll()
                }
                _ = self.setupPeerConnectionLocked(resolution: resolution, fps: fps)
            } else {
                self.stateLock.withLock {
                    self.activeCallId = normalizedId
                }
            }

            self.logger.log(.info, category: "WebRTC", "Eingehendes call-up für \(normalizedId) -> sende accept-call")
            self.onSendAcceptCall?(normalizedId)
        }
    }

    /// Handles incoming `negotiating` SDP (`offer` or `answer`).
    public func handleRemoteSDP(callId: String, type: String, sdp: String) {
        let normalizedId = Self.normalizeCallId(callId)
        signalingQueue.async { [weak self] in
            guard let self else { return }
            let (currentCall, pc, resolution) = self.stateLock.withLock { (self.activeCallId, self.peerConnection, self.targetResolution) }
            if let currentCall, !normalizedId.isEmpty, Self.normalizeCallId(currentCall) != normalizedId {
                self.logger.log(.warn, category: "WebRTC", "Remote SDP (\(type)) für fremde Call-ID \(normalizedId) ignoriert (aktiv: \(currentCall))")
                return
            }
            guard let pc else {
                self.logger.log(.warn, category: "WebRTC", "Remote SDP (\(type)) erhalten, aber keine aktive PeerConnection")
                return
            }

            let sdpType: RTCSdpType
            switch type.lowercased() {
            case "offer":
                sdpType = .offer
            case "answer":
                sdpType = .answer
            case "pranswer":
                sdpType = .prAnswer
            default:
                self.logger.log(.warn, category: "WebRTC", "Unbekannter SDP-Typ: \(type)")
                return
            }

            let remoteDesc = RTCSessionDescription(type: sdpType, sdp: sdp)
            self.logger.log(.info, category: "WebRTC", "Setze Remote SDP (\(type)) für Call \(normalizedId)")

            pc.setRemoteDescription(remoteDesc) { [weak self] error in
                guard let self else { return }
                if let error {
                    self.logger.log(.error, category: "WebRTC", "setRemoteDescription(\(type)) Fehler: \(error.localizedDescription)")
                    return
                }

                self.flushPendingIceCandidates(on: pc)

                if sdpType == .offer {
                    let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
                    pc.answer(for: constraints) { [weak self] answerSDP, ansErr in
                        guard let self else { return }
                        if let ansErr {
                            self.logger.log(.error, category: "WebRTC", "answer(for:) Fehler: \(ansErr.localizedDescription)")
                            return
                        }
                        guard let answerSDP else { return }
                        let bitrate = self.maxBitrateKbps(for: resolution)
                        let optimizedAnswer = Self.optimizeSDPForSMARTBoard(answerSDP.sdp, maxBitrateKbps: bitrate)
                        let finalAnswer = RTCSessionDescription(type: .answer, sdp: optimizedAnswer)
                        pc.setLocalDescription(finalAnswer) { [weak self] setErr in
                            guard let self else { return }
                            if let setErr {
                                self.logger.log(.error, category: "WebRTC", "setLocalDescription(answer) Fehler: \(setErr.localizedDescription)")
                                return
                            }
                            let effectiveCallId = normalizedId.isEmpty ? (currentCall ?? "") : normalizedId
                            self.emitTrackUuidIfNeeded(callId: effectiveCallId)
                            self.logger.log(.info, category: "WebRTC", "Sende SDP Answer für Call \(effectiveCallId)")
                            self.onSendSDP?(effectiveCallId, "answer", finalAnswer.sdp)
                        }
                    }
                }
            }
        }
    }

    /// Handles incoming `negotiating` trickle ICE candidate (silently ignoring empty end-of-candidates strings).
    public func handleRemoteIceCandidate(callId: String, sdpMid: String, sdpMLineIndex: Int32, candidate: String) {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        let normalizedId = Self.normalizeCallId(callId)

        signalingQueue.async { [weak self] in
            guard let self else { return }
            let currentCall = self.stateLock.withLock { self.activeCallId }
            if let currentCall, !normalizedId.isEmpty, Self.normalizeCallId(currentCall) != normalizedId {
                self.logger.log(.warn, category: "WebRTC", "ICE Candidate für fremde Call-ID \(normalizedId) ignoriert (aktiv: \(currentCall))")
                return
            }

            let rtcCandidate = RTCIceCandidate(sdp: trimmed, sdpMLineIndex: sdpMLineIndex, sdpMid: sdpMid.isEmpty ? "0" : sdpMid)
            guard let pc = self.stateLock.withLock({ self.peerConnection }) else {
                self.stateLock.withLock {
                    self.pendingRemoteCandidates.append(rtcCandidate)
                }
                return
            }

            if pc.remoteDescription == nil {
                self.stateLock.withLock {
                    self.pendingRemoteCandidates.append(rtcCandidate)
                }
                return
            }

            pc.add(rtcCandidate) { [weak self] error in
                if let error {
                    self?.logger.log(.warn, category: "WebRTC", "addIceCandidate Fehler: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Pushes a raw `CVPixelBuffer` directly from ScreenCaptureKit's video queue into WebRTC (`RTCVideoSource`).
    public func pushVideoFrame(pixelBuffer: CVPixelBuffer, timestampNs: Int64) {
        let (capturer, source, count) = stateLock.withLock { () -> (RTCVideoCapturer?, RTCVideoSource?, Int) in
            guard let capturer = videoCapturer, let source = videoSource else {
                return (nil, nil, 0)
            }
            pushedFrameCount += 1
            return (capturer, source, pushedFrameCount)
        }
        guard let capturer, let source else { return }

        if count == 1 {
            let w = CVPixelBufferGetWidth(pixelBuffer)
            let h = CVPixelBufferGetHeight(pixelBuffer)
            logger.log(.info, category: "WebRTC", "Erster Video-Frame an RTCVideoSource übergeben (\(w)x\(h))")
        } else if count % 300 == 0 {
            logger.log(.debug, category: "WebRTC", "WebRTC Video-Frames gesendet: \(count)")
        }

        let rtcPixelBuffer = RTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        let frame = RTCVideoFrame(buffer: rtcPixelBuffer, rotation: ._0, timeStampNs: timestampNs)
        source.capturer(capturer, didCapture: frame)
    }

    public func stopCall(sendHangUp: Bool) {
        signalingQueue.async { [weak self] in
            guard let self else { return }
            let callIdToHangUp = self.stateLock.withLock { self.activeCallId }
            if sendHangUp, let callIdToHangUp {
                self.logger.log(.info, category: "WebRTC", "Beende Call \(callIdToHangUp) -> sende hang-up")
                self.onSendHangUp?(callIdToHangUp)
            }
            self.cleanupPeerConnectionLocked()
        }
    }

    // MARK: - Internal Helpers

    private func setupPeerConnectionLocked(resolution: StreamingResolution, fps: Int) -> Bool {
        let config = RTCConfiguration()
        config.iceServers = stateLock.withLock { self.iceServers }
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        config.continualGatheringPolicy = .gatherContinually

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            return false
        }

        let source = factory.videoSource(forScreenCast: true)
        source.adaptOutputFormat(toWidth: Int32(resolution.width), height: Int32(resolution.height), fps: Int32(fps))

        let capturer = RTCVideoCapturer(delegate: source)
        let trackUuid = "{\(UUID().uuidString.lowercased())}"
        let vTrack = factory.videoTrack(with: source, trackId: trackUuid)
        vTrack.isEnabled = true

        let streamId = stateLock.withLock { self.activeStreamId }
        let sender = pc.add(vTrack, streamIds: [streamId])

        if let sender {
            let params = sender.parameters
            let maxBitrate: Int
            switch resolution {
            case .p720: maxBitrate = 2_500_000
            case .p1080: maxBitrate = 4_044_000 // Matches dnrtc::Peer::setMaxBitrate in SMARTMirrorApp.log
            case .p4K: maxBitrate = 8_000_000
            }
            for encoding in params.encodings {
                encoding.maxBitrateBps = NSNumber(value: maxBitrate)
                encoding.maxFramerate = NSNumber(value: fps)
            }
            sender.parameters = params
        }

        let dcConfig = RTCDataChannelConfiguration()
        dcConfig.isOrdered = true
        let dc = pc.dataChannel(forLabel: "montage-data", configuration: dcConfig)

        stateLock.withLock {
            self.peerConnection = pc
            self.videoSource = source
            self.videoCapturer = capturer
            self.videoTrack = vTrack
            self.videoSender = sender
            self.dataChannel = dc
        }
        return true
    }

    private func cleanupPeerConnectionLocked() {
        let (pc, dc) = stateLock.withLock { () -> (RTCPeerConnection?, RTCDataChannel?) in
            let p = peerConnection
            let d = dataChannel
            peerConnection = nil
            videoSource = nil
            videoCapturer = nil
            videoTrack = nil
            videoSender = nil
            dataChannel = nil
            activeCallId = nil
            hasSentTrackUuid = false
            pushedFrameCount = 0
            pendingRemoteCandidates.removeAll()
            return (p, d)
        }
        dc?.close()
        pc?.close()
    }

    private func emitTrackUuidIfNeeded(callId: String) {
        let (shouldSend, trackId, streamId) = stateLock.withLock { () -> (Bool, String, String) in
            guard !hasSentTrackUuid, let track = videoTrack else { return (false, "", "") }
            hasSentTrackUuid = true
            return (true, track.trackId, activeStreamId)
        }
        if shouldSend {
            logger.log(.info, category: "WebRTC", "Sende track-uuid (trackId=screen, uuid=\(trackId), stream=\(streamId))")
            onSendTrackUuid?(callId, "screen", trackId, streamId)
        }
    }

    private func flushPendingIceCandidates(on pc: RTCPeerConnection) {
        let candidates = stateLock.withLock { () -> [RTCIceCandidate] in
            let copy = pendingRemoteCandidates
            pendingRemoteCandidates.removeAll()
            return copy
        }
        for c in candidates {
            pc.add(c) { [weak self] err in
                if let err {
                    self?.logger.log(.warn, category: "WebRTC", "Queued ICE Candidate Fehler: \(err.localizedDescription)")
                }
            }
        }
    }
}

// MARK: - RTCPeerConnectionDelegate

extension WebRTCManager: RTCPeerConnectionDelegate {
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {
        logger.log(.debug, category: "WebRTC", "SignalingState -> \(stateChanged.rawValue)")
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        logger.log(.info, category: "WebRTC", "Remote MediaStream hinzugefügt: \(stream.streamId)")
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {
        logger.log(.info, category: "WebRTC", "Remote MediaStream entfernt: \(stream.streamId)")
    }

    public func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {
        logger.log(.debug, category: "WebRTC", "peerConnectionShouldNegotiate")
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        let label: String
        switch newState {
        case .new: label = "ICE Neu"
        case .checking: label = "ICE Prüfe Pfade…"
        case .connected: label = "ICE Verbunden"
        case .completed: label = "ICE Abgeschlossen"
        case .failed: label = "ICE Fehlgeschlagen"
        case .disconnected: label = "ICE Getrennt"
        case .closed: label = "ICE Geschlossen"
        case .count: label = "ICE"
        @unknown default: label = "ICE (\(newState.rawValue))"
        }
        logger.log(.info, category: "WebRTC", "IceConnectionState -> \(label)")
        onConnectionStateChanged?(label)
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        logger.log(.debug, category: "WebRTC", "IceGatheringState -> \(newState.rawValue)")
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        guard let callId = stateLock.withLock({ activeCallId }) else { return }
        let sdpMid = candidate.sdpMid ?? "0"
        logger.log(.debug, category: "WebRTC", "Lokaler ICE Kandidat (mLine=\(candidate.sdpMLineIndex), mid=\(sdpMid))")
        onSendIceCandidate?(callId, sdpMid, candidate.sdpMLineIndex, candidate.sdp)
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    public func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        logger.log(.info, category: "WebRTC", "Remote DataChannel geöffnet: \(dataChannel.label)")
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        let label: String
        switch newState {
        case .new: label = "WebRTC Neu"
        case .connecting: label = "WebRTC Verbindet…"
        case .connected: label = "WebRTC Verbunden (Streaming aktiv)"
        case .disconnected: label = "WebRTC Getrennt"
        case .failed: label = "WebRTC Fehlgeschlagen"
        case .closed: label = "WebRTC Geschlossen"
        @unknown default: label = "WebRTC (\(newState.rawValue))"
        }
        logger.log(.info, category: "WebRTC", "PeerConnectionState -> \(label)")
        onConnectionStateChanged?(label)
    }
}
