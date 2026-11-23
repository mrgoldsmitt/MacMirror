import Foundation

/// Reconstructed `MeetingIDFactory` (`0x100237300`) from `SMARTMirrorApp`:
/// - `MeetingIDFactory::isValid(QString)`: validates 6-digit, 8-digit, 10-digit numeric IDs, or room names (`DEFAULT_ROOM_NAMES`).
/// - `MeetingIDFactory::resolve(QString)`:
///   - A 10-digit Meeting ID is an unsigned 32-bit integer encoding an IPv4 address (`QHostAddress(uint32)`), connecting directly to `wss://<ip>:8443`.
///   - A 6-to-8 digit Meeting ID or Room Name resolves via `_montage._tcp.local.` mDNS discovery or DisplayNote Cloud XMPP/REST (`xmpp.displaynote.com:443`).
public enum MeetingIDFactory {

    public enum ConnectionRoute: Equatable {
        /// 10-digit Meeting ID -> Direct IPv4 Secure WebSocket `wss://<ip>:8443`
        case directIP(ipAddress: String, port: UInt16, rawUInt32: UInt32)
        /// 6-to-8 digit Session ID -> mDNS `_montage._tcp.local.` or Cloud XMPP (`xmpp.displaynote.com:443`)
        case cloudOrMDNS(sessionID: String)
        /// Named Room (`DEFAULT_ROOM_NAMES` feature flag)
        case roomName(name: String)
        /// Built-in local loopback receiver simulator for testing on Mac without physical SMART Board
        case localLoopbackDemo(sessionID: String)
    }

    /// Checks whether a Session ID string is valid according to SMART Mirror rules.
    public static func isValid(_ rawInput: String) -> Bool {
        let cleaned = normalize(rawInput)
        guard !cleaned.isEmpty else { return false }
        if cleaned.uppercased() == "DEMO" || cleaned == "000000" {
            return true
        }
        let allDigits = cleaned.allSatisfy(\.isNumber)
        if allDigits {
            if cleaned.count == 10, let val = UInt64(cleaned), val <= UInt64(UInt32.max), val > 0 {
                return true
            }
            if (6...8).contains(cleaned.count) {
                return true
            }
            return false
        }
        // DEFAULT_ROOM_NAMES feature flag allows alphanumeric room names (3..32 chars)
        return (3...32).contains(cleaned.count)
    }

    /// Normalizes a user-entered Session ID (strips spaces and hyphens).
    public static func normalize(_ rawInput: String) -> String {
        rawInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
    }

    /// Resolves a Meeting ID string into its target connection route, matching `MeetingIDFactory::resolve(QString)` (`0x100237470`).
    public static func resolve(_ rawInput: String, defaultPort: UInt16 = 8443) -> ConnectionRoute? {
        let cleaned = normalize(rawInput)
        guard isValid(cleaned) else { return nil }

        if cleaned.uppercased() == "DEMO" || cleaned == "000000" {
            return .localLoopbackDemo(sessionID: cleaned == "000000" ? "000000" : "DEMO")
        }

        if cleaned.count == 10, cleaned.allSatisfy(\.isNumber), let value64 = UInt64(cleaned), value64 <= UInt64(UInt32.max) {
            let ipValue = UInt32(value64)
            let ipString = ipv4String(from: ipValue)
            return .directIP(ipAddress: ipString, port: defaultPort, rawUInt32: ipValue)
        }

        if cleaned.allSatisfy(\.isNumber) {
            return .cloudOrMDNS(sessionID: cleaned)
        }

        return .roomName(name: cleaned)
    }

    /// Encodes an IPv4 address string (e.g. `"192.168.1.50"`) into a 10-digit SMART Mirror Meeting ID (`"3232235826"`),
    /// matching `MeetingIDFactory::generate(QString)` (`0x100237350`).
    public static func generate10DigitID(fromIPv4 ipString: String) -> String? {
        let octets = ipString.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return nil }
        let value: UInt32 = (UInt32(octets[0]) << 24)
            | (UInt32(octets[1]) << 16)
            | (UInt32(octets[2]) << 8)
            | UInt32(octets[3])
        return String(format: "%010u", value)
    }

    /// Converts a 32-bit host-order integer into dotted-quad IPv4 string (`QHostAddress(uint32).toString()`).
    public static func ipv4String(from value: UInt32) -> String {
        let b0 = (value >> 24) & 0xFF
        let b1 = (value >> 16) & 0xFF
        let b2 = (value >> 8) & 0xFF
        let b3 = value & 0xFF
        return "\(b0).\(b1).\(b2).\(b3)"
    }
}
