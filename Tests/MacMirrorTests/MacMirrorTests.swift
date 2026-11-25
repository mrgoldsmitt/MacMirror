import XCTest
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
}
