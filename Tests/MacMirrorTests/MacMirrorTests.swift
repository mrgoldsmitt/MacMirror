import XCTest
import WebRTC
import CoreGraphics
@testable import MacMirror

final class MacMirrorTests: XCTestCase {

    func testClientSettingsDecryptionAndRoundtrip() throws {
        let configManager = AppConfigManager.shared
        XCTAssertFalse(configManager.decryptedXML.isEmpty, "ClientSettings.dn should decrypt to non-empty XML")
        XCTAssertEqual(configManager.backendConfig.appId, "f10632d2-9fbf-11e8-8999-ff918fb3468a")
        XCTAssertEqual(configManager.backendConfig.flavour, "Smart")
        XCTAssertEqual(configManager.backendConfig.xmppHost, "xmpp.displaynote.com")
        XCTAssertEqual(configManager.backendConfig.xmppPort, 443)
        XCTAssertEqual(configManager.backendConfig.xmppNode, "mco.2.49")
        XCTAssertEqual(configManager.backendConfig.xmppPassword, "LL1npSzYin7scJ8R")
        XCTAssertEqual(configManager.backendConfig.stunTurnSharedKey, "DD847958-B828-4B35-B285-9AC5E85357E4")
        XCTAssertEqual(configManager.backendConfig.bonjourServiceType, "_montage._tcp")
    }

    func testTEACipherEncryptDecryptRoundtrip() {
        let plaintext = "3232235826:MacBookPro"
        let cipherHex = CryptoService.teaEncrypt(plaintext)
        XCTAssertFalse(cipherHex.isEmpty)
        XCTAssertEqual(cipherHex.count % 16, 0)

        let decrypted = CryptoService.teaDecrypt(cipherHex)
        XCTAssertEqual(decrypted, plaintext)
    }

    func testMeetingIDFactory10DigitIPResolutionAndGeneration() {
        let ip = "192.168.1.50"
        let generatedID = MeetingIDFactory.generate10DigitID(fromIPv4: ip)
        XCTAssertEqual(generatedID, "3232235826")

        let route = MeetingIDFactory.resolve("3232235826")
        XCTAssertEqual(route, .directIP(ipAddress: "192.168.1.50", port: 8443, rawUInt32: 3232235826))

        let cloudRoute = MeetingIDFactory.resolve("648291")
        XCTAssertEqual(cloudRoute, .cloudOrMDNS(sessionID: "648291"))

        let roomRoute = MeetingIDFactory.resolve("PhysikRaum101")
        XCTAssertEqual(roomRoute, .roomName(name: "PhysikRaum101"))
    }

    func testSharedMediaItemZipBugfix() {
        let zipURL = URL(fileURLWithPath: "/tmp/projekt_ergebnisse.zip")
        let inferred = SharedMediaItem.MediaType.infer(from: zipURL)
        XCTAssertEqual(inferred, .zip, "ZIP files must resolve to MediaType.zip (fixing SharedItemsPanel.qml:306 bug)")
        XCTAssertEqual(inferred.categoryTab, .other)
    }

    func testXMPPReceiverJidXMLParsingSuccessAnd404Error() throws {
        let successXML = """
        <iq from='meetings.swoodle.service.xmpp.displaynote.com' to='mco.2.49@xmpp.displaynote.com/X/TEST' type='result' id='req_1'>
          <meetings xmlns='https://www.swoopit.com/ns/meetings' ts='1795635828401'>
            <receiver-jid meeting-id='090006' meeting-unique-id='uuid-1234' receiver-jid='rx-090006@xmpp.displaynote.com/Board' status='active' branding='Smart'>
              <services>
                <service name='websocket' host='10.20.30.40' port='8443'/>
                <service name='websocket-alt' host='192.168.178.10' port='8443'/>
              </services>
            </receiver-jid>
          </meetings>
        </iq>
        """
        let parsed = try XMPPClient.parseReceiverJidResponse(xml: successXML)
        XCTAssertEqual(parsed.meetingID, "090006")
        XCTAssertEqual(parsed.meetingUUID, "uuid-1234")
        XCTAssertEqual(parsed.receiverJID, "rx-090006@xmpp.displaynote.com/Board")
        XCTAssertEqual(parsed.status, "active")
        XCTAssertEqual(parsed.branding, "Smart")
        XCTAssertEqual(parsed.services.count, 2)
        XCTAssertEqual(parsed.services[0], XMPPServiceDefinition(name: "websocket", host: "10.20.30.40", port: 8443))
        XCTAssertEqual(parsed.services[1], XMPPServiceDefinition(name: "websocket-alt", host: "192.168.178.10", port: 8443))

        let error404XML = """
        <iq to='mco.2.49@xmpp.displaynote.com/X/TEST' from='meetings.swoodle.service.xmpp.displaynote.com' type='error' id='req_1'>
          <error code='404' type='cancel'>
            <item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>
            <meetings xmlns='https://www.swoopit.com/ns/meetings' ts='1795635828401' type='error'>Meeting not found: 090006</meetings>
          </error>
        </iq>
        """
        XCTAssertThrowsError(try XMPPClient.parseReceiverJidResponse(xml: error404XML)) { err in
            guard case XMPPError.meetingError(let code, let message) = err else {
                XCTFail("Expected XMPPError.meetingError, got \(err)")
                return
            }
            XCTAssertEqual(code, 404)
            XCTAssertTrue(message.contains("090006"))
        }
    }

    func testFileLoggerWritesPersistentLogToDisk() {
        let marker = "UNIT_TEST_LOG_MARKER_\(UUID().uuidString)"
        FileLogger.shared.logSync(.info, category: "Tests", marker)
        let recent = FileLogger.shared.recentLines(limit: 50)
        XCTAssertTrue(recent.contains(where: { $0.contains(marker) }), "Log marker should be persisted in \(FileLogger.shared.logFileURL.path)")
    }

    func testLiveStunTurnCredentialsFetch() async {
        let config = AppConfigManager.shared.backendConfig
        let creds = await StunTurnClient.fetchCredentials(config: config)
        XCTAssertNotNil(creds, "Live STUN/TURN REST API should return valid credentials")
        if let creds {
            XCTAssertFalse(creds.username.isEmpty)
            XCTAssertFalse(creds.password.isEmpty)
            XCTAssertFalse(creds.uris.isEmpty)
        }
    }

    func testLiveXMPPStartTLSAndRequestReceiverJid090006() async throws {
        let config = AppConfigManager.shared.backendConfig
        let client = XMPPClient()
        let boundJID = try await client.connect(config: config)
        XCTAssertTrue(boundJID.contains("mco.2.49@xmpp.displaynote.com/X/"), "Expected bound JID, got \(boundJID)")

        do {
            let res = try await client.requestReceiverJid(meetingID: "090006")
            XCTAssertFalse(res.receiverJID.isEmpty)
        } catch let error as XMPPError {
            // Since we are outside the work network and session 090006 is inactive, server returns 404 Meeting not found
            if case .meetingError(let code, let message) = error {
                XCTAssertEqual(code, 404, "Expected HTTP/XMPP 404 for inactive meeting, got \(code): \(message)")
                XCTAssertTrue(message.contains("090006"))
            } else {
                XCTFail("Expected clean server response or 404 MeetingError, got XMPPError: \(error)")
            }
        }
        client.disconnect()
    }

    func testOptimizeSDPForSMARTBoardPrioritizesH264AndSetsBitrate() {
        let sampleSDP = [
            "v=0",
            "o=- 12345 2 IN IP4 127.0.0.1",
            "s=-",
            "t=0 0",
            "m=video 9 UDP/TLS/RTP/SAVPF 96 98 100 102",
            "c=IN IP4 0.0.0.0",
            "a=rtpmap:96 VP8/90000",
            "a=rtpmap:98 VP9/90000",
            "a=rtpmap:100 H264/90000",
            "a=rtpmap:102 H264/90000",
            "m=application 9 UDP/DTLS/SCTP webrtc-datachannel",
            "c=IN IP4 0.0.0.0",
            ""
        ].joined(separator: "\r\n")

        let optimized = WebRTCManager.optimizeSDPForSMARTBoard(sampleSDP, maxBitrateKbps: 4044)
        let lines = optimized.components(separatedBy: "\r\n")
        let videoLine = lines.first(where: { $0.hasPrefix("m=video ") })
        XCTAssertEqual(videoLine, "m=video 9 UDP/TLS/RTP/SAVPF 100 102 96 98")
        XCTAssertTrue(lines.contains("b=AS:4044"))
    }

    func testWebRTCCallIdUnbracedAndAcceptCallGeneratesH264OfferAndTrackUuid() {
        XCTAssertEqual(
            WebRTCManager.normalizeCallId("{2B522F62-DB20-4404-8268-A49003F7509A}"),
            "2b522f62-db20-4404-8268-a49003f7509a"
        )

        let manager = WebRTCManager()
        let callUpExp = expectation(description: "call-up emitted without braces")
        let trackUuidExp = expectation(description: "track-uuid emitted")
        let offerExp = expectation(description: "offer SDP emitted")

        let expectedCallId = "2b522f62-db20-4404-8268-a49003f7509a"
        manager.onSendCallUp = { callId in
            XCTAssertEqual(callId, expectedCallId)
            XCTAssertFalse(callId.hasPrefix("{"))
            XCTAssertFalse(callId.hasSuffix("}"))
            callUpExp.fulfill()
            // Simulate exact school receiver response: unbraced callId in accept-call
            manager.handleAcceptCall(callId: callId)
        }

        manager.onSendTrackUuid = { callId, trackId, uuid, streamId in
            XCTAssertEqual(callId, expectedCallId)
            XCTAssertEqual(trackId, "screen")
            XCTAssertTrue(uuid.hasPrefix("{") && uuid.hasSuffix("}"))
            XCTAssertTrue(streamId.hasPrefix("{") && streamId.hasSuffix("}"))
            trackUuidExp.fulfill()
        }

        manager.onSendSDP = { callId, type, sdp in
            XCTAssertEqual(callId, expectedCallId)
            XCTAssertEqual(type, "offer")
            XCTAssertTrue(sdp.contains("b=AS:4044"), "Offer should enforce 4044 kbps bitrate for 1080p")
            let sdpLines = sdp.components(separatedBy: "\r\n")
            if let mVideo = sdpLines.first(where: { $0.hasPrefix("m=video ") }),
               let firstH264 = sdpLines.first(where: { $0.uppercased().contains("H264/90000") && $0.hasPrefix("a=rtpmap:") }) {
                let h264PT = String(firstH264.dropFirst("a=rtpmap:".count).split(separator: " ").first ?? "")
                let videoPTs = mVideo.split(separator: " ").dropFirst(3).map(String.init)
                XCTAssertEqual(videoPTs.first, h264PT, "H264 payload type should be first in m=video")
            }
            offerExp.fulfill()
        }

        manager.startOutgoingCall(callId: "{2b522f62-db20-4404-8268-a49003f7509a}", resolution: .p1080, fps: 60)
        wait(for: [callUpExp, trackUuidExp, offerExp], timeout: 8.0)
        manager.stopCall(sendHangUp: false)
    }

    func testFallbackCGImageToNV12PixelBufferConversion() throws {
        let width = 320
        let height = 180
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        ctx.setFillColor(red: 0.35, green: 0.18, blue: 0.51, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try XCTUnwrap(ctx.makeImage())

        let pixelBuffer = try XCTUnwrap(ScreenCaptureService.makeNV12PixelBuffer(from: cgImage, width: width, height: height))
        XCTAssertEqual(CVPixelBufferGetWidth(pixelBuffer), width)
        XCTAssertEqual(CVPixelBufferGetHeight(pixelBuffer), height)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(pixelBuffer), kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)

        let rtcBuffer = RTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        XCTAssertEqual(rtcBuffer.width, Int32(width))
        XCTAssertEqual(rtcBuffer.height, Int32(height))
    }
}
