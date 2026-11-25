import Foundation
import SystemConfiguration

/// Represents the decrypted configuration from `ClientSettings.dn` and `config.json` / `featureFlags.json`,
/// plus user settings persisted safely in `~/Library/Application Support/SMARTMirrorNative/`
/// (fixing the original app's bug of writing to `Contents/MacOS/ClientSettings.dn` with mode `0777`).
public struct SMARTBackendConfig: Codable, Equatable, Sendable {
    public var xmppResource: String = "X/{C541F086-0D17-48B3-801B-70FC260D9F5A}"
    public var xmppPort: Int = 443
    public var xmppPassword: String = "LL1npSzYin7scJ8R"
    public var xmppNode: String = "mco.2.49"
    public var xmppHost: String = "xmpp.displaynote.com"
    public var xmppDomain: String = "xmpp.displaynote.com"

    public var stunURL: String = "stun:stun.l.google.com:19302"
    public var stunTurnSharedKey: String = "DD847958-B828-4B35-B285-9AC5E85357E4"

    public var restVersion: String = "1.0"
    public var updateHost: String = "https://montage-updates.displaynote.com"
    public var stunTurnHost: String = "https://stun-turn-rest-api.displaynote.com"
    public var restHost: String = "https://montage.displaynote.com"
    public var authHost: String = "https://montage-auth.displaynote.com"

    public var bonjourServiceType: String = "_montage._tcp"
    public var bonjourDomain: String = "local."

    public var joinMontageURL: String = "smartmirrorlink"
    public var voipSupported: Bool = true
    public var supportURL: String = "https://www.smarttech.com/smartmirrorhelp"
    public var privacyURL: String = "https://www.smarttech.com/Legal/Privacy%20Policies/Privacy-Policy"
    public var release: String = "smart"
    public var organization: String = "SMART Technologies ULC"
    public var appName: String = "SMART Mirror App"
    public var appId: String = "f10632d2-9fbf-11e8-8999-ff918fb3468a"
    public var flavour: String = "Smart"
    public var domain: String = "smartmirror.link"
    public var channel: String = "released"
    public var versionName: String = "2.49.1"
    public var buildNumber: String = "50573"
    public var apCheckURL: String = "https://local.joinmontage.com/info.json"

    public init() {}

    /// Parses the decrypted XML from `ClientSettings.dn`
    public static func parse(xmlString: String) -> SMARTBackendConfig {
        var config = SMARTBackendConfig()
        func extractTag(_ tag: String, in section: String? = nil) -> String? {
            let scope: String
            if let section = section,
               let secRange = xmlString.range(of: "<\(section)>([\\s\\S]*?)</\(section)>", options: .regularExpression) {
                scope = String(xmlString[secRange])
            } else {
                scope = xmlString
            }
            let pattern = "<\(tag)>([^<]*)</\(tag)>"
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: scope, range: NSRange(scope.startIndex..., in: scope)),
                  let range = Range(match.range(at: 1), in: scope) else {
                return nil
            }
            return String(scope[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let val = extractTag("resource", in: "xmpp") { config.xmppResource = val }
        if let val = extractTag("port", in: "xmpp"), let port = Int(val) { config.xmppPort = port }
        if let val = extractTag("password", in: "xmpp") { config.xmppPassword = val }
        if let val = extractTag("node", in: "xmpp") { config.xmppNode = val }
        if let val = extractTag("host", in: "xmpp") { config.xmppHost = val }
        if let val = extractTag("domain", in: "xmpp") { config.xmppDomain = val }

        if let val = extractTag("stunurl", in: "stunturn") { config.stunURL = val }
        if let val = extractTag("sharedkey", in: "stunturn") { config.stunTurnSharedKey = val }

        if let val = extractTag("version", in: "rest") { config.restVersion = val }
        if let val = extractTag("updatehost", in: "rest") { config.updateHost = val }
        if let val = extractTag("stunturnhost", in: "rest") { config.stunTurnHost = val }
        if let val = extractTag("host", in: "rest") { config.restHost = val }
        if let val = extractTag("authhost", in: "rest") { config.authHost = val }

        if let val = extractTag("registertype", in: "resolve") { config.bonjourServiceType = val }
        if let val = extractTag("url", in: "joinmontage") { config.joinMontageURL = val }

        if let val = extractTag("support", in: "app") { config.supportURL = val }
        if let val = extractTag("organization", in: "app") { config.organization = val }
        if let val = extractTag("name", in: "app") { config.appName = val }
        if let val = extractTag("id", in: "app") { config.appId = val }
        if let val = extractTag("flavour", in: "app") { config.flavour = val }
        if let val = extractTag("domain", in: "app") { config.domain = val }
        if let val = extractTag("channel", in: "app") { config.channel = val }
        if let val = extractTag("url", in: "apcheck") { config.apCheckURL = val }

        return config
    }
}

public enum StreamingResolution: String, CaseIterable, Codable, Identifiable, Sendable {
    case p720 = "720p"
    case p1080 = "1080p"
    case p4K = "4K (2160p)"

    public var id: String { rawValue }

    public var width: Int {
        switch self {
        case .p720: return 1280
        case .p1080: return 1920
        case .p4K: return 3840
        }
    }

    public var height: Int {
        switch self {
        case .p720: return 720
        case .p1080: return 1080
        case .p4K: return 2160
        }
    }
}

public enum ProxyMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case none = "none"
    case autoDetect = "autoDetect"
    case pacScript = "pacScript"
    case manual = "manual"

    public var id: String { rawValue }
}

public enum ManualProxyType: String, CaseIterable, Codable, Identifiable, Sendable {
    case http = "HTTP"
    case socks5 = "SOCKS5"

    public var id: String { rawValue }
}

public enum AppLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case german = "de"
    case english = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .german: return "Deutsch (de-DE)"
        case .english: return "English (en-GB)"
        }
    }
}

public enum ServerRegion: String, CaseIterable, Codable, Identifiable, Sendable {
    case europe = "EU"
    case usAndWorld = "US"

    public var id: String { rawValue }
}

/// User preferences stored safely in `~/Library/Application Support/SMARTMirrorNative/user_settings.json`
public struct UserSettings: Codable, Equatable, Sendable {
    public var attendeeName: String = Host.current().localizedName ?? "MacBook Pro"
    public var lastSessionID: String = ""
    public var resolution: StreamingResolution = .p1080
    /// Fixed macOS bug: Original app hid `highFrameRateBtn` behind `Qt.platform.os === "windows"`
    public var highFrameRate60FPS: Bool = true
    /// Fixed macOS bug: Original app disabled `muteLocalAudio` on macOS ("TODO: cannot mute MacOS system audio")
    public var muteLocalAudioDuringShare: Bool = false
    public var shareSystemAudio: Bool = true
    public var touchbackControlEnabled: Bool = true
    public var rememberQualityChoice: Bool = true
    public var proxyMode: ProxyMode = .autoDetect
    public var pacScriptURL: String = ""
    public var manualProxyType: ManualProxyType = .http
    public var manualProxyHost: String = ""
    public var manualProxyPort: Int = 8080
    public var manualProxyUsername: String = ""
    public var language: AppLanguage = .german
    public var serverRegion: ServerRegion = .europe

    public init() {}
}

/// Manages configuration loading, decryption of `ClientSettings.dn`, macOS System Proxy inspection,
/// and safe persistence in `~/Library/Application Support/SMARTMirrorNative/`.
public final class AppConfigManager: ObservableObject {
    public static let shared = AppConfigManager()

    @Published public var backendConfig: SMARTBackendConfig
    @Published public var userSettings: UserSettings {
        didSet {
            saveUserSettings()
        }
    }
    @Published public private(set) var decryptedXML: String = ""
    @Published public private(set) var configSourceDescription: String = ""

    public let appSupportDirectory: URL
    public let settingsFileURL: URL

    public init() {
        let fm = FileManager.default
        let baseSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = baseSupport.appendingPathComponent("SMARTMirrorNative", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.appSupportDirectory = dir
        self.settingsFileURL = dir.appendingPathComponent("user_settings.json")

        // Load user settings from Application Support
        if let data = try? Data(contentsOf: settingsFileURL),
           let decoded = try? JSONDecoder().decode(UserSettings.self, from: data) {
            self.userSettings = decoded
        } else {
            self.userSettings = UserSettings()
        }

        // Load and decrypt ClientSettings.dn using montagebox_key-nopass.pem
        self.backendConfig = SMARTBackendConfig()
        loadAndDecryptBackendConfig()
    }

    public func loadAndDecryptBackendConfig() {
        let installedSettingsPath = "/Applications/SMART Mirror App.app/Contents/MacOS/ClientSettings.dn"
        let bundleCertURL = Bundle.module.url(forResource: "montagebox_key-nopass", withExtension: "pem", subdirectory: "Certificates")
        let bundleSettingsURL = Bundle.module.url(forResource: "ClientSettings", withExtension: "dn", subdirectory: "Assets")

        guard let certURL = bundleCertURL,
              let pemString = try? String(contentsOf: certURL, encoding: .utf8) else {
            self.configSourceDescription = "Standard-Konfiguration (Zertifikat nicht gefunden)"
            return
        }

        let key = CryptoService.deriveClientSettingsKey(pemString: pemString)
        let payload: String
        let sourceLabel: String

        if FileManager.default.isReadableFile(atPath: installedSettingsPath),
           let installedContent = try? String(contentsOfFile: installedSettingsPath, encoding: .utf8) {
            payload = installedContent
            sourceLabel = "/Applications/SMART Mirror App.app/Contents/MacOS/ClientSettings.dn (AES-256-CBC entschlüsselt)"
        } else if let bundledURL = bundleSettingsURL,
                  let bundledContent = try? String(contentsOf: bundledURL, encoding: .utf8) {
            payload = bundledContent
            sourceLabel = "Bundled ClientSettings.dn (AES-256-CBC entschlüsselt)"
        } else {
            self.configSourceDescription = "Integrierte SMART Mirror v2.49.1 Konfiguration"
            return
        }

        do {
            let xml = try CryptoService.decryptClientSettings(payload: payload, key: key)
            self.decryptedXML = xml
            self.backendConfig = SMARTBackendConfig.parse(xmlString: xml)
            self.configSourceDescription = sourceLabel
        } catch {
            self.configSourceDescription = "Fallback-Konfiguration (\(error.localizedDescription))"
        }
    }

    public func saveUserSettings() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(userSettings) {
            try? data.write(to: settingsFileURL, options: .atomic)
        }
    }

    /// Reads native macOS system proxy configuration via `SCDynamicStoreCopyProxies`
    /// (fixing the original app where `SystemProxy` and `ProxyAutoConfiguration` were disabled on macOS).
    public func detectMacOSSystemProxySummary() -> String {
        guard let proxiesCF = SCDynamicStoreCopyProxies(nil) as? [String: Any] else {
            return "Kein macOS-System-Proxy aktiv (Direktverbindung)"
        }
        if let pacEnabled = proxiesCF[kSCPropNetProxiesProxyAutoConfigEnable as String] as? Int,
           pacEnabled == 1,
           let pacURL = proxiesCF[kSCPropNetProxiesProxyAutoConfigURLString as String] as? String {
            return "macOS PAC aktiv: \(pacURL)"
        }
        if let httpEnabled = proxiesCF[kSCPropNetProxiesHTTPEnable as String] as? Int,
           httpEnabled == 1,
           let host = proxiesCF[kSCPropNetProxiesHTTPProxy as String] as? String,
           let port = proxiesCF[kSCPropNetProxiesHTTPPort as String] as? Int {
            return "macOS HTTP-Proxy aktiv: \(host):\(port)"
        }
        if let socksEnabled = proxiesCF[kSCPropNetProxiesSOCKSEnable as String] as? Int,
           socksEnabled == 1,
           let host = proxiesCF[kSCPropNetProxiesSOCKSProxy as String] as? String,
           let port = proxiesCF[kSCPropNetProxiesSOCKSPort as String] as? Int {
            return "macOS SOCKS-Proxy aktiv: \(host):\(port)"
        }
        return "macOS System-Proxy erkannt: Direktverbindung (Kein Proxy konfiguriert)"
    }
}
