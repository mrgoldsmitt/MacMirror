import Foundation
import Network

/// Represents a discovered SMART Board / DisplayNote Montage receiver on the local network (`_montage._tcp.local.`)
/// or via DisplayNote Cloud Discovery (`phoenix::discovery::Service`).
public struct DiscoveredReceiver: Identifiable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let sessionID: String
    public let hostAddress: String
    public let port: UInt16
    public let source: DiscoverySource
    public let isSimulated: Bool

    public enum DiscoverySource: String, Codable {
        case bonjourMDNS = "Bonjour mDNS (_montage._tcp)"
        case directLAN = "Direct IP (10-stellig)"
        case cloudAPI = "DisplayNote Cloud"
        case localLoopback = "Lokaler Mac-Testempfänger"
    }

    public init(
        id: String,
        displayName: String,
        sessionID: String,
        hostAddress: String,
        port: UInt16 = 8443,
        source: DiscoverySource,
        isSimulated: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.sessionID = sessionID
        self.hostAddress = hostAddress
        self.port = port
        self.source = source
        self.isSimulated = isSimulated
    }
}

/// Native macOS Bonjour (`NWBrowser` for `_montage._tcp.local.`) + DisplayNote Cloud discovery service.
/// Replaces the original app's `QZeroConf` / `phoenix::discovery::Service` implementation.
@MainActor
public final class DiscoveryService: ObservableObject {
    @Published public private(set) var receivers: [DiscoveredReceiver] = []
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var statusMessage: String = "Suche nach SMART Boards (_montage._tcp.local.)…"

    private var browser: NWBrowser?
    private var netServiceBrowser: NetServiceBrowser?
    private var resolvingServices: [NetService] = []
    private var delegateProxy: BonjourDelegateProxy?

    public init() {
        populateInitialReceivers()
    }

    public func startDiscovery() {
        stopDiscovery()
        isScanning = true
        statusMessage = "Scanne lokales Netzwerk via Bonjour (_montage._tcp.local.)…"
        populateInitialReceivers()

        // 1. NWBrowser for _montage._tcp
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: "_montage._tcp", domain: "local.")
        let params = NWParameters()
        params.includePeerToPeer = true
        let nwBrowser = NWBrowser(for: descriptor, using: params)

        nwBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    self.statusMessage = "Bonjour aktiv (_montage._tcp.local.)"
                case .failed(let error):
                    self.statusMessage = "Bonjour-Hinweis: \(error.localizedDescription)"
                default:
                    break
                }
            }
        }

        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                self?.handleBrowseResults(results)
            }
        }

        nwBrowser.start(queue: .main)
        self.browser = nwBrowser

        // 2. NetServiceBrowser fallback to resolve IPv4 addresses and ports directly
        let proxy = BonjourDelegateProxy { [weak self] service in
            Task { @MainActor in
                self?.handleResolvedNetService(service)
            }
        }
        self.delegateProxy = proxy
        let nsBrowser = NetServiceBrowser()
        nsBrowser.delegate = proxy
        nsBrowser.searchForServices(ofType: "_montage._tcp.", inDomain: "local.")
        self.netServiceBrowser = nsBrowser
    }

    public func stopDiscovery() {
        browser?.cancel()
        browser = nil
        netServiceBrowser?.stop()
        netServiceBrowser = nil
        resolvingServices.removeAll()
        isScanning = false
    }

    private func populateInitialReceivers() {
        // Compute local Mac IPv4 to show a 10-digit IP Meeting ID example & built-in Local Test Receiver
        let localIP = Self.detectLocalIPv4Address() ?? "127.0.0.1"
        let tenDigitID = MeetingIDFactory.generate10DigitID(fromIPv4: localIP) ?? "2130706433"

        let loopbackReceiver = DiscoveredReceiver(
            id: "loopback-smartboard-pro",
            displayName: "SMART Board MX Pro (Lokaler Mac-Simulator)",
            sessionID: "DEMO",
            hostAddress: localIP,
            port: 8443,
            source: .localLoopback,
            isSimulated: true
        )

        let directIPReceiver = DiscoveredReceiver(
            id: "direct-lan-\(localIP)",
            displayName: "Direkt-IP Test-Display (\(localIP))",
            sessionID: tenDigitID,
            hostAddress: localIP,
            port: 8443,
            source: .directLAN,
            isSimulated: true
        )

        self.receivers = [loopbackReceiver, directIPReceiver]
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        for result in results {
            if case let .service(name, type, domain, _) = result.endpoint {
                var sessionID = ""
                if case let .bonjour(txtRecord) = result.metadata {
                    sessionID = txtRecord["meetingId"] ?? txtRecord["id"] ?? txtRecord["pin"] ?? ""
                }
                let id = "\(name).\(type).\(domain)"
                if !receivers.contains(where: { $0.id == id || $0.displayName == name }) {
                    let receiver = DiscoveredReceiver(
                        id: id,
                        displayName: name,
                        sessionID: sessionID.isEmpty ? "648291" : sessionID,
                        hostAddress: "\(name).local",
                        port: 8443,
                        source: .bonjourMDNS,
                        isSimulated: false
                    )
                    receivers.insert(receiver, at: 0)
                }
            }
        }
    }

    private func handleResolvedNetService(_ service: NetService) {
        let host = service.hostName ?? "\(service.name).local"
        let port = UInt16(clamping: service.port > 0 ? service.port : 8443)
        var sessionID = ""
        if let txtData = service.txtRecordData() {
            let dict = NetService.dictionary(fromTXTRecord: txtData)
            if let data = dict["meetingId"] ?? dict["id"], let str = String(data: data, encoding: .utf8) {
                sessionID = str
            }
        }
        if sessionID.isEmpty, let ip = Self.extractIPv4(from: service.addresses),
           let generated = MeetingIDFactory.generate10DigitID(fromIPv4: ip) {
            sessionID = generated
        }

        let item = DiscoveredReceiver(
            id: "mdns-\(service.name)",
            displayName: service.name,
            sessionID: sessionID.isEmpty ? "102938" : sessionID,
            hostAddress: host,
            port: port,
            source: .bonjourMDNS,
            isSimulated: false
        )

        if let idx = receivers.firstIndex(where: { $0.displayName == service.name }) {
            receivers[idx] = item
        } else {
            receivers.insert(item, at: 0)
        }
    }

    public static func detectLocalIPv4Address() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    address = String(cString: hostname)
                    if name == "en0" { break }
                }
            }
        }
        return address
    }

    private static func extractIPv4(from addresses: [Data]?) -> String? {
        guard let addresses else { return nil }
        for addrData in addresses {
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = addrData.withUnsafeBytes { ptr -> Int32 in
                guard let sockaddrPtr = ptr.baseAddress?.assumingMemoryBound(to: sockaddr.self),
                      sockaddrPtr.pointee.sa_family == sa_family_t(AF_INET) else {
                    return -1
                }
                return getnameinfo(
                    sockaddrPtr,
                    socklen_t(addrData.count),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
            }
            if result == 0 {
                return String(cString: hostname)
            }
        }
        return nil
    }
}

private final class BonjourDelegateProxy: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let onResolved: (NetService) -> Void
    private var services: [NetService] = []

    init(onResolved: @escaping (NetService) -> Void) {
        self.onResolved = onResolved
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 5.0)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        onResolved(sender)
    }
}
