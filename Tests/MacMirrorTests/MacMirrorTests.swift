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
}
