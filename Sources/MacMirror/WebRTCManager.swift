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
    /// and emits `onSendCallUp(callId)`.
    public func startOutgoingCall(callId: String, resolution: StreamingResolution, fps: Int) {
        signalingQueue.async { [weak self] in
            guard let self else { return }
            self.cleanupPeerConnectionLocked()

            self.stateLock.withLock {
                self.activeCallId = callId
                self.activeStreamId = "{\(UUID().uuidString.lowercased())}"
                self.targetResolution = resolution
                self.targetFPS = fps
                self.hasSentTrackUuid = false
                self.pendingRemoteCandidates.removeAll()
            }

            guard self.setupPeerConnectionLocked(resolution: resolution, fps: fps) else {
                self.logger.log(.error, category: "WebRTC", "RTCPeerConnection konnte für Call \(callId) nicht erstellt werden.")
                return
            }

            self.logger.log(.info, category: "WebRTC", "Starte ausgehenden Call \(callId) (\(resolution.width)x\(resolution.height) @ \(fps) FPS) -> sende call-up")
            self.onSendCallUp?(callId)
        }
    }

    /// Invoked when the SMART Board receiver answers `call-up` with `accept-call`.
    /// Creates an SDP Offer, applies local description, sends `negotiating(offer)` and `track-uuid`.
    public func handleAcceptCall(callId: String) {
        signalingQueue.async { [weak self] in
            guard let self else { return }
            let currentCall = self.stateLock.withLock { self.activeCallId }
            guard currentCall == nil || currentCall?.lowercased() == callId.lowercased() else {
                self.logger.log(.warn, category: "WebRTC", "accept-call für fremde Call-ID \(callId) ignoriert (aktiv: \(currentCall ?? "nil"))")
                return
            }

            guard let pc = self.stateLock.withLock({ self.peerConnection }) else {
                self.logger.log(.warn, category: "WebRTC", "accept-call erhalten, aber PeerConnection ist nil")
                return
            }

            self.logger.log(.info, category: "WebRTC", "accept-call erhalten für \(callId) -> erzeuge SDP Offer")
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

                pc.setLocalDescription(sdp) { [weak self] setErr in
                    guard let self else { return }
                    if let setErr {
                        self.logger.log(.error, category: "WebRTC", "setLocalDescription(offer) fehlgeschlagen: \(setErr.localizedDescription)")
                        return
                    }
                    self.emitTrackUuidIfNeeded(callId: callId)
                    self.logger.log(.info, category: "WebRTC", "Sende SDP Offer für Call \(callId) (\(sdp.sdp.count) Bytes)")
                    self.onSendSDP?(callId, "offer", sdp.sdp)
                }
            }
        }
    }

    /// Handles an incoming `call-up` from the receiver by ensuring the PeerConnection is prepared and sending `accept-call`.
    public func handleIncomingCallUp(callId: String, resolution: StreamingResolution, fps: Int) {
        signalingQueue.async { [weak self] in
            guard let self else { return }
            let existingPC = self.stateLock.withLock { self.peerConnection }
            if existingPC == nil {
                self.stateLock.withLock {
                    self.activeCallId = callId
                    self.activeStreamId = "{\(UUID().uuidString.lowercased())}"
                    self.targetResolution = resolution
                    self.targetFPS = fps
                    self.hasSentTrackUuid = false
                    self.pendingRemoteCandidates.removeAll()
                }
                _ = self.setupPeerConnectionLocked(resolution: resolution, fps: fps)
            } else {
                self.stateLock.withLock {
                    self.activeCallId = callId
                }
            }

            self.logger.log(.info, category: "WebRTC", "Eingehendes call-up für \(callId) -> sende accept-call")
            self.onSendAcceptCall?(callId)
        }
    }

    /// Handles incoming `negotiating` SDP (`offer` or `answer`).
    public func handleRemoteSDP(callId: String, type: String, sdp: String) {
        signalingQueue.async { [weak self] in
            guard let self else { return }
            guard let pc = self.stateLock.withLock({ self.peerConnection }) else {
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
            self.logger.log(.info, category: "WebRTC", "Setze Remote SDP (\(type)) für Call \(callId)")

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
                        pc.setLocalDescription(answerSDP) { [weak self] setErr in
                            guard let self else { return }
                            if let setErr {
                                self.logger.log(.error, category: "WebRTC", "setLocalDescription(answer) Fehler: \(setErr.localizedDescription)")
                                return
                            }
                            self.emitTrackUuidIfNeeded(callId: callId)
                            self.logger.log(.info, category: "WebRTC", "Sende SDP Answer für Call \(callId)")
                            self.onSendSDP?(callId, "answer", answerSDP.sdp)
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

        signalingQueue.async { [weak self] in
            guard let self else { return }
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
        let (capturer, source) = stateLock.withLock { (videoCapturer, videoSource) }
        guard let capturer, let source else { return }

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
