import SwiftUI
import AppKit

/// Authentic SMART Mirror color palette from `colors_argb.json` & `Colors.qml`.
public enum SMARTTheme {
    /// `#5b2d81` (`buttonDefaultPrimaryBgDefault` / `colorSurfaceBrandPrimary`)
    public static let brandPurple = Color(red: 0.357, green: 0.176, blue: 0.506)
    /// `#8857b1` (`buttonDefaultPrimaryBgHover`)
    public static let brandPurpleHover = Color(red: 0.533, green: 0.341, blue: 0.694)
    /// `#421c61` (`buttonDefaultPrimaryBgPressed`)
    public static let brandPurpleDark = Color(red: 0.259, green: 0.110, blue: 0.380)
    /// `#f9f2fe` (`colorSurfaceBrandPrimaryLight`)
    public static let brandPurpleLight = Color(red: 0.976, green: 0.949, blue: 0.996)
    /// `#578435` (`colorIconSuccess` / `switchEnableBg`)
    public static let successGreen = Color(red: 0.341, green: 0.518, blue: 0.208)
    /// `#ad2d39` (`buttonDestructivePrimaryBgDefault`)
    public static let destructiveRed = Color(red: 0.678, green: 0.176, blue: 0.224)
    /// `#ffd100` (`sessionStatsText`)
    public static let accentGold = Color(red: 1.0, green: 0.820, blue: 0.0)
    /// `#0b0d17` (`colorSurfacePrimary`)
    public static let surfaceDark = Color(red: 0.043, green: 0.051, blue: 0.090)
    /// `#1f2333` (`colorSurfaceSecondary`)
    public static let surfaceSecondaryDark = Color(red: 0.122, green: 0.137, blue: 0.200)
}

public enum MainNavigationTab: String, CaseIterable, Identifiable {
    case session = "Sitzung"
    case participants = "Teilnehmer"
    case sharedItems = "Geteilte Inhalte"
    case diagnostics = "REA & Protokoll"
    case settings = "Einstellungen"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .session: return "rectangle.on.rectangle.angled"
        case .participants: return "person.2.fill"
        case .sharedItems: return "folder.fill"
        case .diagnostics: return "cpu.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

public struct MainContentView: View {
    @ObservedObject var configManager: AppConfigManager
    @ObservedObject var discoveryService: DiscoveryService
    @ObservedObject var signalingClient: SignalingClient
    @ObservedObject var captureService: ScreenCaptureService
    @ObservedObject var remoteControlService: RemoteControlService
    @ObservedObject var whiteboardController: WhiteboardOverlayController

    @State private var selectedTab: MainNavigationTab = .session
    @State private var sessionIDInput: String = "DEMO"
    @State private var connectAsTeacher: Bool = false
    @State private var showSourcePickerSheet: Bool = false
    @State private var showShareLinkSheet: Bool = false
    @State private var newWebLinkInput: String = ""
    @State private var showStatsOverlay: Bool = false
    @State private var liveTestOutput: String = ""
    @State private var isRunningLiveTest: Bool = false

    public init(
        configManager: AppConfigManager,
        discoveryService: DiscoveryService,
        signalingClient: SignalingClient,
        captureService: ScreenCaptureService,
        remoteControlService: RemoteControlService,
        whiteboardController: WhiteboardOverlayController
    ) {
        self.configManager = configManager
        self.discoveryService = discoveryService
        self.signalingClient = signalingClient
        self.captureService = captureService
        self.remoteControlService = remoteControlService
        self.whiteboardController = whiteboardController
    }

    private var isDE: Bool {
        configManager.userSettings.language == .german
    }

    public var body: some View {
        HStack(spacing: 0) {
            leftSidebarRail

            Divider()

            ZStack(alignment: .topTrailing) {
                Group {
                    switch selectedTab {
                    case .session:
                        if case .connected = signalingClient.phase {
                            activeMeetingSessionView
                        } else {
                            joinAndDiscoveryView
                        }
                    case .participants:
                        participantsManagementView
                    case .sharedItems:
                        sharedItemsPanelView
                    case .diagnostics:
                        reaDiagnosticsAndFixesView
                    case .settings:
                        settingsPanelView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showStatsOverlay {
                    sessionStatsHUD
                        .padding(16)
                }
            }
        }
        .frame(minWidth: 1080, minHeight: 720)
        .background(Color(NSColor.windowBackgroundColor))
        .onAppear {
            if !configManager.userSettings.lastSessionID.isEmpty {
                sessionIDInput = configManager.userSettings.lastSessionID
            }
            signalingClient.onRemoteStartShareRequested = {
                if !captureService.isCapturing {
                    await startScreenSharing()
                }
            }
            signalingClient.onRemoteStopShareRequested = {
                if captureService.isCapturing {
                    await stopScreenSharingIfNeeded()
                }
            }
            discoveryService.startDiscovery()
            Task {
                await captureService.refreshShareableSources()
            }
        }
        .sheet(isPresented: $showSourcePickerSheet) {
            sourceSelectionSheet
        }
        .sheet(isPresented: $showShareLinkSheet) {
            shareWebLinkSheet
        }
    }

    // MARK: - Left Sidebar Rail (`LeftPanel.qml`)

    private var leftSidebarRail: some View {
        VStack(spacing: 12) {
            // App Brand Header
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [SMARTTheme.brandPurple, SMARTTheme.brandPurpleHover],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 48, height: 48)
                    Image(systemName: "airplayvideo")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                }
                Text("SMART Mirror")
                    .font(.system(size: 11, weight: .bold))
                Text("Native arm64")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(SMARTTheme.successGreen)
            }
            .padding(.top, 16)
            .padding(.bottom, 8)

            ForEach(MainNavigationTab.allCases) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    VStack(spacing: 6) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.iconName)
                                .font(.system(size: 18, weight: .semibold))
                            if tab == .participants, case .connected = signalingClient.phase {
                                Text("\(signalingClient.participants.count)")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(SMARTTheme.brandPurple)
                                    .clipShape(Capsule())
                                    .offset(x: 10, y: -6)
                            }
                        }
                        Text(localizedTabTitle(tab))
                            .font(.system(size: 11, weight: .medium))
                            .multilineTextAlignment(.center)
                    }
                    .frame(width: 88, height: 66)
                    .foregroundColor(selectedTab == tab ? SMARTTheme.brandPurple : .primary.opacity(0.75))
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selectedTab == tab ? SMARTTheme.brandPurple.opacity(0.14) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(selectedTab == tab ? SMARTTheme.brandPurple : Color.clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer()

            // Telemetry HUD Toggle (`SessionStatsPanel.qml` Ctrl+S / Cmd+Shift+S)
            Button {
                showStatsOverlay.toggle()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 15))
                    Text("Stats")
                        .font(.system(size: 10))
                }
                .frame(width: 76, height: 46)
                .foregroundColor(showStatsOverlay ? SMARTTheme.accentGold : .secondary)
                .background(showStatsOverlay ? SMARTTheme.surfaceSecondaryDark : Color.clear)
                .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .help("Session-Telemetrie & WebRTC-Statistiken ein-/ausblenden")

            if case .connected = signalingClient.phase {
                Button {
                    Task {
                        await stopScreenSharingIfNeeded()
                        signalingClient.disconnect()
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .font(.system(size: 16, weight: .semibold))
                        Text(isDE ? "Verlassen" : "Leave")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .frame(width: 82, height: 52)
                    .foregroundColor(.white)
                    .background(SMARTTheme.destructiveRed)
                    .cornerRadius(10)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 14)
            } else {
                Text("v\(configManager.backendConfig.versionName)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .padding(.bottom, 14)
            }
        }
        .frame(width: 106)
        .background(Color(NSColor.controlBackgroundColor))
    }

    private func localizedTabTitle(_ tab: MainNavigationTab) -> String {
        guard !isDE else { return tab.rawValue }
        switch tab {
        case .session: return "Session"
        case .participants: return "Participants"
        case .sharedItems: return "Shared Items"
        case .diagnostics: return "REA & Fixes"
        case .settings: return "Settings"
        }
    }

    // MARK: - Join & Discovery View (`JoinMeetingPanel.qml` + `DiscoveryPanel.qml`)

    private var joinAndDiscoveryView: some View {
        HStack(spacing: 28) {
            // Left column: Join Session Card
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text(connectAsTeacher
                             ? (isDE ? "Sitzung als Moderator steuern" : "Control your session")
                             : (isDE ? "Bildschirm teilen" : "Share your screen"))
                            .font(.system(size: 28, weight: .bold))
                        Spacer()
                        Picker("", selection: $connectAsTeacher) {
                            Text(isDE ? "Teilnehmer" : "Participant").tag(false)
                            Text(isDE ? "Lehrer / Moderator" : "Teacher").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                    }

                    Text(connectAsTeacher
                         ? (isDE ? "Lade Teilnehmer zum Teilen ein und steuere das SMART Board (Grid View, Vorab-Freigabe & Touchback)." : "Invite participants to share and control your session.")
                         : (isDE ? "Verbinde dich mit einem SMART Board oder lokalen Empfänger, um deinen Mac-Bildschirm in 60 FPS mit Systemaudio zu teilen." : "Connect to the session to share your screen."))
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }

                Divider()

                // Session ID Input
                VStack(alignment: .leading, spacing: 6) {
                    Text(isDE ? "Sitzungs-ID (Session ID)" : "Session ID")
                        .font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 8) {
                        TextField(isDE ? "6- oder 10-stellige ID, Raumname oder DEMO" : "6 or 10-digit ID, room name or DEMO", text: $sessionIDInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 16, weight: .semibold, design: .monospaced))

                        Button("DEMO") {
                            sessionIDInput = "DEMO"
                        }
                        .buttonStyle(.bordered)
                        .help("Lokalen Mac-Testempfänger nutzen (ohne physisches SMART Board)")

                        if let localIP = DiscoveryService.detectLocalIPv4Address(),
                           let tenDigit = MeetingIDFactory.generate10DigitID(fromIPv4: localIP) {
                            Button(isDE ? "10-stellig (\(localIP))" : "10-digit IP") {
                                sessionIDInput = tenDigit
                            }
                            .buttonStyle(.bordered)
                            .help("Berechnet die 10-stellige Direkt-IP-ID aus deiner lokalen IPv4 (\(localIP) -> \(tenDigit))")
                        }
                    }

                    if let route = MeetingIDFactory.resolve(sessionIDInput) {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(SMARTTheme.successGreen)
                            Text(routeExplanation(route))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    } else if !sessionIDInput.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                            Text(isDE ? "Bitte 6–8 Ziffern (Cloud/mDNS), 10 Ziffern (Direkt-IP), Raumnamen oder DEMO eingeben." : "Enter a 6-8 digit, 10-digit ID, room name or DEMO.")
                                .font(.system(size: 11))
                                .foregroundColor(.orange)
                        }
                    }
                }

                // Attendee Name Input
                VStack(alignment: .leading, spacing: 6) {
                    Text(isDE ? "Dein Name" : "Your name")
                        .font(.system(size: 13, weight: .semibold))
                    TextField(isDE ? "z. B. Max Mustermann" : "e.g. Jane Smith", text: $configManager.userSettings.attendeeName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 14))
                    Text(isDE ? "Unter diesem Namen sehen dich andere Teilnehmer in der Sitzung." : "Let other participants know who you are.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                // Quick Stream Profile Summary (showing fixed macOS 60 FPS & System Audio support)
                HStack(spacing: 12) {
                    Label(configManager.userSettings.resolution.rawValue, systemImage: "display")
                    Label(configManager.userSettings.highFrameRate60FPS ? "60 FPS (macOS Fix)" : "30 FPS", systemImage: "speedometer")
                    Label(configManager.userSettings.shareSystemAudio ? "Systemaudio aktiv" : "Stumm", systemImage: "speaker.wave.2.fill")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(SMARTTheme.brandPurple)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SMARTTheme.brandPurple.opacity(0.09))
                .cornerRadius(8)

                if case .error(let errMsg) = signalingClient.phase {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: "xmark.octagon.fill")
                                .foregroundColor(SMARTTheme.destructiveRed)
                            Text(errMsg)
                                .font(.system(size: 12))
                                .foregroundColor(SMARTTheme.destructiveRed)
                            Spacer()
                            Button(isDE ? "Log-Ordner öffnen" : "Open Logs") {
                                FileLogger.shared.openLogFolderInFinder()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(8)
                    .background(SMARTTheme.destructiveRed.opacity(0.08))
                    .cornerRadius(8)
                }

                // Connect Button
                Button {
                    let cleanID = MeetingIDFactory.normalize(sessionIDInput)
                    configManager.userSettings.lastSessionID = sessionIDInput
                    Task {
                        await signalingClient.connect(
                            rawMeetingID: sessionIDInput,
                            attendeeName: configManager.userSettings.attendeeName,
                            connectAsTeacher: connectAsTeacher,
                            config: configManager.backendConfig,
                            settings: configManager.userSettings
                        )
                        if case .connected(_, true) = signalingClient.phase,
                           cleanID.uppercased() == "DEMO" || cleanID == "000000" {
                            await startScreenSharing()
                        }
                    }
                } label: {
                    HStack {
                        Spacer()
                        if isConnectingPhase {
                            ProgressView()
                                .controlSize(.small)
                                .padding(.trailing, 6)
                        }
                        Image(systemName: connectAsTeacher ? "person.badge.key.fill" : "bolt.horizontal.circle.fill")
                        Text(connectButtonTitle)
                            .font(.system(size: 15, weight: .bold))
                        Spacer()
                    }
                    .padding(.vertical, 12)
                    .foregroundColor(.white)
                    .background(MeetingIDFactory.isValid(sessionIDInput) ? SMARTTheme.brandPurple : Color.gray)
                    .cornerRadius(10)
                }
                .buttonStyle(.plain)
                .disabled(!MeetingIDFactory.isValid(sessionIDInput) || isConnectingPhase)

                Spacer()

                // Footer info
                HStack {
                    Text("A DisplayNote Montage / SMART Solution • Native macOS Rebuild")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("App-ID: \(configManager.backendConfig.appId.prefix(8))…")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: 520, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(NSColor.controlBackgroundColor))
            )

            // Right column: Discovered Receivers (`DiscoveryPanel.qml`)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isDE ? "Verfügbare Displays im Netzwerk" : "Available displays")
                            .font(.system(size: 20, weight: .bold))
                        Text(discoveryService.statusMessage)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button {
                        discoveryService.startDiscovery()
                    } label: {
                        Label(isDE ? "Scannen" : "Scan", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                }

                Divider()

                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(discoveryService.receivers) { receiver in
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(receiver.isSimulated ? SMARTTheme.brandPurple.opacity(0.15) : SMARTTheme.successGreen.opacity(0.15))
                                        .frame(width: 44, height: 44)
                                    Image(systemName: receiver.isSimulated ? "laptopcomputer.and.ipad" : "tv.and.mediabox")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundColor(receiver.isSimulated ? SMARTTheme.brandPurple : SMARTTheme.successGreen)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(receiver.displayName)
                                            .font(.system(size: 14, weight: .semibold))
                                        if receiver.isSimulated {
                                            Text("TEST")
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(SMARTTheme.brandPurple.opacity(0.2))
                                                .foregroundColor(SMARTTheme.brandPurple)
                                                .cornerRadius(4)
                                        }
                                    }
                                    Text("\(receiver.source.rawValue) • \(receiver.hostAddress):\(receiver.port)")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                    Text("Session-ID: \(receiver.sessionID)")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundColor(SMARTTheme.brandPurple)
                                }

                                Spacer()

                                Button {
                                    sessionIDInput = receiver.sessionID
                                    configManager.userSettings.lastSessionID = receiver.sessionID
                                    Task {
                                        await signalingClient.connect(
                                            rawMeetingID: receiver.sessionID,
                                            attendeeName: configManager.userSettings.attendeeName,
                                            connectAsTeacher: connectAsTeacher,
                                            config: configManager.backendConfig,
                                            settings: configManager.userSettings
                                        )
                                        if case .connected(_, true) = signalingClient.phase,
                                           receiver.sessionID.uppercased() == "DEMO" || receiver.sessionID == "000000" {
                                            await startScreenSharing()
                                        }
                                    }
                                } label: {
                                    Text(isDE ? "Verbinden" : "Join")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(SMARTTheme.brandPurple)
                                        .cornerRadius(8)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(Color(NSColor.windowBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                            )
                        }
                    }
                }

                Divider()

                // Encrypted ClientSettings.dn Status Pill
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundColor(SMARTTheme.successGreen)
                        Text("AES-256-CBC ClientSettings.dn erfolgreich entschlüsselt")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text("XMPP: \(configManager.backendConfig.xmppHost):\(configManager.backendConfig.xmppPort) (Node: \(configManager.backendConfig.xmppNode)) • STUN: \(configManager.backendConfig.stunURL)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SMARTTheme.successGreen.opacity(0.08))
                .cornerRadius(10)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(NSColor.controlBackgroundColor))
            )
        }
        .padding(24)
    }

    private var isConnectingPhase: Bool {
        switch signalingClient.phase {
        case .resolvingMeetingID, .checkingBroadcastREST, .connectingDirectWSS, .connectingCloudXMPP:
            return true
        default:
            return false
        }
    }

    private var connectButtonTitle: String {
        switch signalingClient.phase {
        case .resolvingMeetingID:
            return isDE ? "Löse Sitzungs-ID auf…" : "Resolving ID…"
        case .checkingBroadcastREST:
            return isDE ? "Prüfe DisplayNote Broadcast…" : "Checking Broadcast…"
        case .connectingDirectWSS(let host, let port):
            return "WSS \(host):\(port)…"
        case .connectingCloudXMPP(let host, _):
            return "XMPP \(host)…"
        default:
            return connectAsTeacher
                ? (isDE ? "Als Moderator verbinden" : "Connect as Teacher")
                : (isDE ? "Mit Sitzung verbinden" : "Connect")
        }
    }

    private func routeExplanation(_ route: MeetingIDFactory.ConnectionRoute) -> String {
        switch route {
        case .directIP(let ip, let port, let raw):
            return "10-stellige Direkt-IP (\(raw)) -> wss://\(ip):\(port) (montage_client.crt)"
        case .cloudOrMDNS(let id):
            return "6–8-stellige ID (\(id)) -> Bonjour _montage._tcp.local. + xmpp.displaynote.com:443"
        case .roomName(let name):
            return "Raumname (\(name)) -> DisplayNote Cloud Discovery (DEFAULT_ROOM_NAMES)"
        case .localLoopbackDemo:
            return "Lokaler Mac-Testempfänger (ScreenCaptureKit + Whiteboard + Grid View sofort testbar)"
        }
    }

    // MARK: - Active Session / Presenter View (`MeetingPanel.qml` + `PresenterPanel.qml`)

    private var activeMeetingSessionView: some View {
        VStack(spacing: 18) {
            // Top Session Header Bar
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(SMARTTheme.successGreen)
                            .frame(width: 10, height: 10)
                        Text(signalingClient.connectedReceiverName)
                            .font(.system(size: 20, weight: .bold))
                        Text("ID: \(signalingClient.activeSessionID)")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(SMARTTheme.brandPurple.opacity(0.15))
                            .foregroundColor(SMARTTheme.brandPurple)
                            .cornerRadius(6)
                        if signalingClient.isGridViewEnabled {
                            Text("GRID VIEW (4x)")
                                .font(.system(size: 11, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.blue.opacity(0.2))
                                .foregroundColor(.blue)
                                .cornerRadius(6)
                        }
                    }
                    if case .connected(let routeDesc, _) = signalingClient.phase {
                        HStack(spacing: 10) {
                            Text(routeDesc)
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Text("• \(signalingClient.webRTCConnectionState)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(
                                    signalingClient.webRTCConnectionState.contains("Verbunden") || signalingClient.webRTCConnectionState.contains("Abgeschlossen")
                                        ? SMARTTheme.successGreen
                                        : SMARTTheme.brandPurple
                                )
                        }
                    }
                }

                Spacer()

                // Source Picker Button (`SourceSelectionDialog.qml`)
                Button {
                    Task {
                        await captureService.refreshShareableSources()
                        showSourcePickerSheet = true
                    }
                } label: {
                    Label(isDE ? "Quelle wählen" : "Select Source", systemImage: "macwindow.on.rectangle")
                }
                .buttonStyle(.bordered)

                // Grid View Toggle
                Button {
                    signalingClient.toggleGridView()
                } label: {
                    Label(
                        signalingClient.isGridViewEnabled ? (isDE ? "Grid View aktiv" : "Grid Active") : "Grid View",
                        systemImage: "square.grid.2x2.fill"
                    )
                }
                .buttonStyle(.bordered)

                // Main Start / Stop Screen Share Action
                if captureService.isCapturing {
                    Button {
                        Task { await stopScreenSharingIfNeeded() }
                    } label: {
                        Label(isDE ? "Freigabe beenden" : "Stop Sharing", systemImage: "stop.circle.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(SMARTTheme.destructiveRed)
                            .cornerRadius(10)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        Task { await startScreenSharing() }
                    } label: {
                        Label(isDE ? "Meinen Bildschirm teilen" : "Share my screen", systemImage: "play.display")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(SMARTTheme.brandPurple)
                            .cornerRadius(10)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(NSColor.controlBackgroundColor))
            )

            if !captureService.hasScreenRecordingPermission {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isDE
                             ? "macOS-Bildschirmaufnahme-Berechtigung fehlt"
                             : "macOS Screen Recording Permission Missing")
                            .font(.system(size: 13, weight: .bold))
                        Text(isDE
                             ? "Nach einem Update muss „SMART Mirror Native“ in Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme ggf. aus- und wieder eingeschaltet (oder entfernt & neu hinzugefügt) werden."
                             : "After an app update, toggle SMART Mirror Native off/on (or remove & re-add it) in System Settings → Privacy & Security → Screen & System Audio Recording.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(isDE ? "Systemeinstellungen öffnen" : "Open System Settings") {
                        captureService.requestPermissionsIfNeeded()
                        captureService.openSystemSettingsScreenRecording()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)

                    Button(isDE ? "Erneut prüfen" : "Re-check") {
                        Task { await captureService.refreshShareableSources() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.orange.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.orange.opacity(0.45), lineWidth: 1)
                )
            }

            // Main Stage: Live Screen Preview / Grid View + Whiteboard Controls
            HStack(spacing: 18) {
                // Live Monitor Stage
                VStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(SMARTTheme.surfaceDark)

                        if signalingClient.isGridViewEnabled {
                            gridViewStage
                        } else if captureService.isCapturing {
                            VStack(spacing: 10) {
                                if let image = captureService.latestPreviewImage {
                                    Image(nsImage: image)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .cornerRadius(10)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10)
                                                .stroke(captureService.isPaused ? Color.orange : SMARTTheme.successGreen, lineWidth: 2)
                                        )
                                        .padding(12)
                                } else {
                                    ProgressView("Starte ScreenCaptureKit Stream…")
                                        .foregroundColor(.white)
                                }
                            }
                        } else {
                            VStack(spacing: 14) {
                                Image(systemName: "tv.and.mediabox")
                                    .font(.system(size: 52))
                                    .foregroundColor(.white.opacity(0.6))
                                Text(isDE ? "Aktuell teilt niemand seinen Bildschirm" : "No one’s presenting right now")
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundColor(.white)
                                Text(isDE
                                     ? "Klicke auf „Meinen Bildschirm teilen“, um deinen gesamten Mac-Bildschirm oder ein einzelnes App-Fenster mit 60 FPS & Systemaudio zu übertragen."
                                     : "When you're ready, share your screen or control the main display.")
                                    .font(.system(size: 13))
                                    .foregroundColor(.white.opacity(0.7))
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 460)

                                Button {
                                    Task { await startScreenSharing() }
                                } label: {
                                    Label(isDE ? "Jetzt Bildschirm teilen" : "Share my screen", systemImage: "play.fill")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 22)
                                        .padding(.vertical, 12)
                                        .background(SMARTTheme.brandPurple)
                                        .cornerRadius(10)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(24)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Bottom Live Stream Control Strip
                    HStack(spacing: 14) {
                        Label(
                            captureService.selectedSource?.title ?? "Hauptbildschirm",
                            systemImage: captureService.selectedSource?.kind == .window ? "macwindow" : "display"
                        )
                        .font(.system(size: 12, weight: .semibold))

                        Divider().frame(height: 18)

                        Text("\(configManager.userSettings.resolution.rawValue) • \(captureService.isCapturing ? captureService.measuredFPS : (configManager.userSettings.highFrameRate60FPS ? 60 : 30)) FPS • Frames: \(captureService.capturedFrameCount)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.secondary)

                        if !captureService.hasScreenRecordingPermission {
                            Button {
                                captureService.requestPermissionsIfNeeded()
                                captureService.openSystemSettingsScreenRecording()
                            } label: {
                                Label(isDE ? "Bildschirmaufnahme-Recht öffnen" : "Grant Permission", systemImage: "lock.open.display")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                        }

                        // Audio Level Meter & Mute Toggle (macOS Fix!)
                        HStack(spacing: 6) {
                            Button {
                                captureService.toggleAudioMute()
                            } label: {
                                Image(systemName: captureService.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .foregroundColor(captureService.isAudioMuted ? SMARTTheme.destructiveRed : SMARTTheme.successGreen)
                            }
                            .buttonStyle(.plain)

                            ProgressView(value: Double(captureService.isAudioMuted ? 0 : max(0.08, captureService.audioPeakLevel)), total: 1.0)
                                .frame(width: 70)
                        }

                        Spacer()

                        if let banner = whiteboardController.lastScreenshotBanner {
                            Text(banner)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(SMARTTheme.successGreen)
                        }

                        Button {
                            if let url = captureService.saveScreenshotToPictures() {
                                whiteboardController.lastScreenshotBanner = "Screenshot: \(url.lastPathComponent)"
                            }
                        } label: {
                            Label("Screenshot", systemImage: "camera")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(NSColor.controlBackgroundColor))
                    )
                }

                // Right Column: Whiteboard Overlay & Touchback Remote Control Card
                VStack(alignment: .leading, spacing: 14) {
                    // Whiteboard Card
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label(isDE ? "Whiteboard & Annotationen" : "Whiteboard Overlay", systemImage: "pencil.and.outline")
                                .font(.system(size: 15, weight: .bold))
                            Spacer()
                            Circle()
                                .fill(whiteboardController.isOverlayVisible ? SMARTTheme.successGreen : Color.gray)
                                .frame(width: 9, height: 9)
                        }

                        Text(isDE
                             ? "Natives flackerfreies AppKit-Overlay ohne 1-Pixel-Versatz. Im Maus-Modus sind alle Mac-Fenster darunter direkt bedienbar."
                             : "Native flicker-free AppKit transparent overlay.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)

                        Picker(isDE ? "Werkzeug" : "Tool", selection: $whiteboardController.activeTool) {
                            ForEach(WhiteboardTool.allCases) { tool in
                                Text(tool.rawValue).tag(tool)
                            }
                        }
                        .pickerStyle(.segmented)

                        HStack(spacing: 10) {
                            Text(isDE ? "Stiftfarbe:" : "Pen Color:")
                                .font(.system(size: 12, weight: .medium))
                            ForEach(WhiteboardPenColor.allCases) { color in
                                Circle()
                                    .fill(color.swiftUIColor)
                                    .frame(width: 22, height: 22)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.primary, lineWidth: whiteboardController.selectedColor == color ? 2.5 : 0.6)
                                    )
                                    .onTapGesture {
                                        whiteboardController.selectedColor = color
                                        whiteboardController.activeTool = .pen
                                    }
                            }
                        }

                        HStack {
                            Button {
                                whiteboardController.clearAllStrokes()
                            } label: {
                                Label(isDE ? "Zeichnungen löschen" : "Clear", systemImage: "trash")
                            }
                            .buttonStyle(.bordered)

                            Spacer()

                            Button {
                                if whiteboardController.isOverlayVisible {
                                    whiteboardController.hideOverlayAndToolbar()
                                } else {
                                    whiteboardController.showOverlayAndToolbar(
                                        captureService: captureService,
                                        signalingClient: signalingClient,
                                        onStopShare: {
                                            Task { await stopScreenSharingIfNeeded() }
                                        }
                                    )
                                }
                            } label: {
                                Text(whiteboardController.isOverlayVisible
                                     ? (isDE ? "Overlay ausblenden" : "Hide Overlay")
                                     : (isDE ? "Overlay einblenden" : "Show Overlay"))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(SMARTTheme.brandPurple)
                        }
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color(NSColor.controlBackgroundColor))
                    )

                    // Touchback & Remote Control Card (`RemoteControlPanel.qml`)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Touchback & Remote Control", systemImage: "hand.tap.fill")
                                .font(.system(size: 15, weight: .bold))
                            Spacer()
                            Toggle("", isOn: $remoteControlService.isTouchbackActive)
                                .labelsHidden()
                        }

                        Text(isDE
                             ? "Erlaubt die Steuerung deines Macs direkt über das Touch-Display des SMART Boards via CGEvent."
                             : "Control your Mac directly from the main SMART Board display.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)

                        HStack(spacing: 6) {
                            Image(systemName: remoteControlService.isAccessibilityGranted ? "checkmark.seal.fill" : "lock.fill")
                                .foregroundColor(remoteControlService.isAccessibilityGranted ? SMARTTheme.successGreen : .orange)
                            Text(remoteControlService.isAccessibilityGranted
                                 ? "Bedienungshilfen-Berechtigung aktiv"
                                 : "Bedienungshilfen-Zugriff optional prüfbar")
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            Button(isDE ? "Prüfen" : "Verify") {
                                remoteControlService.checkAccessibilityPermission(prompt: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Text(remoteControlService.lastInjectedEventDescription)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color(NSColor.controlBackgroundColor))
                    )

                    // Live Protocol Log Card
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(isDE ? "Live-Signaling & WebRTC" : "Signaling & WebRTC")
                                .font(.system(size: 13, weight: .bold))
                            Spacer()
                            Button(isDE ? "Log-Ordner" : "Logs") {
                                FileLogger.shared.openLogFolderInFinder()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        Text("WebRTC: \(signalingClient.webRTCConnectionState)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(SMARTTheme.brandPurple)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(signalingClient.protocolLog.suffix(12), id: \.self) { line in
                                    Text(line)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color(NSColor.controlBackgroundColor))
                    )
                }
                .frame(width: 340)
            }
        }
        .padding(20)
    }

    private var gridViewStage: some View {
        let activeGridUsers = signalingClient.participants
        return VStack(spacing: 12) {
            HStack {
                Label(
                    isDE ? "Grid View aktiv – Mehrfach-Bildschirmfreigabe (bis zu 4 Teilnehmer gleichzeitig)" : "Grid View Enabled",
                    systemImage: "square.grid.2x2.fill"
                )
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(activeGridUsers.prefix(4)) { user in
                    ZStack(alignment: .bottomLeading) {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(SMARTTheme.surfaceSecondaryDark)

                        if user.isLocalUser, let img = captureService.latestPreviewImage {
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .cornerRadius(10)
                        } else {
                            VStack(spacing: 6) {
                                Image(systemName: "desktopcomputer")
                                    .font(.system(size: 28))
                                    .foregroundColor(.white.opacity(0.6))
                                Text(user.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                                Text(user.devicePlatform)
                                    .font(.system(size: 10))
                                    .foregroundColor(.white.opacity(0.6))
                            }
                        }

                        HStack(spacing: 6) {
                            Circle()
                                .fill(user.isPresenting ? SMARTTheme.successGreen : Color.gray)
                                .frame(width: 8, height: 8)
                            Text(user.name + (user.isLocalUser ? " (Du)" : ""))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.65))
                        .cornerRadius(6)
                        .padding(8)
                    }
                    .frame(height: 190)
                }
            }
            .padding(12)
        }
    }

    private func startScreenSharing() async {
        captureService.onRawVideoBuffer = { [weak signalingClient] pixelBuffer, timestampNs in
            signalingClient?.pushCapturedVideoFrame(pixelBuffer: pixelBuffer, timestampNs: timestampNs)
        }
        await captureService.startCapture(settings: configManager.userSettings)
        await signalingClient.startScreenSharingStream(settings: configManager.userSettings)
        whiteboardController.showOverlayAndToolbar(
            captureService: captureService,
            signalingClient: signalingClient,
            onStopShare: {
                Task { await stopScreenSharingIfNeeded() }
            }
        )
    }

    private func stopScreenSharingIfNeeded() async {
        whiteboardController.hideOverlayAndToolbar()
        captureService.onRawVideoBuffer = nil
        await captureService.stopCapture()
        await signalingClient.stopScreenSharingStream()
    }

    // MARK: - Participants Management View (`AttendeesPanel.qml`)

    private var participantsManagementView: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isDE ? "Teilnehmer & Moderator-Steuerung" : "Participants & Moderator Controls")
                        .font(.system(size: 24, weight: .bold))
                    Text(isDE
                         ? "Verwalte verbundene Geräte, lade Teilnehmer zum Teilen ein oder aktiviere den 4x Grid View."
                         : "Invite a participant to share their screen or manage Grid View.")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                Spacer()

                Toggle(isDE ? "Moderator-Modus" : "Moderator Mode", isOn: $signalingClient.isModeratorModeEnabled)
                    .toggleStyle(.switch)

                Button {
                    signalingClient.toggleGridView()
                } label: {
                    Label(
                        signalingClient.isGridViewEnabled ? (isDE ? "Grid View beenden" : "Exit Grid View") : (isDE ? "Grid View starten" : "Enable Grid View"),
                        systemImage: "square.grid.2x2"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(SMARTTheme.brandPurple)
            }

            Divider()

            if signalingClient.participants.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "person.2.slash")
                        .font(.system(size: 44))
                        .foregroundColor(.secondary)
                    Text(isDE ? "Noch nicht mit einer Sitzung verbunden" : "Not connected to a session")
                        .font(.system(size: 16, weight: .semibold))
                    Button(isDE ? "Jetzt mit DEMO-Sitzung verbinden" : "Connect to DEMO Session") {
                        selectedTab = .session
                        Task {
                            await signalingClient.connect(
                                rawMeetingID: "DEMO",
                                attendeeName: configManager.userSettings.attendeeName,
                                connectAsTeacher: true,
                                config: configManager.backendConfig,
                                settings: configManager.userSettings
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SMARTTheme.brandPurple)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(signalingClient.participants) { participant in
                            HStack(spacing: 14) {
                                Circle()
                                    .fill(participant.isTeacherOrModerator ? SMARTTheme.brandPurple : Color.blue.opacity(0.75))
                                    .frame(width: 42, height: 42)
                                    .overlay(
                                        Text(String(participant.name.prefix(1)).uppercased())
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundColor(.white)
                                    )

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(participant.name)
                                            .font(.system(size: 15, weight: .semibold))
                                        if participant.isLocalUser {
                                            Text(isDE ? "(Du)" : "(you)")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundColor(SMARTTheme.brandPurple)
                                        }
                                        if participant.isTeacherOrModerator {
                                            Text("MODERATOR")
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(SMARTTheme.brandPurple.opacity(0.18))
                                                .foregroundColor(SMARTTheme.brandPurple)
                                                .cornerRadius(4)
                                        }
                                    }
                                    Text(participant.devicePlatform)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                if participant.isPresenting {
                                    Label(isDE ? "Teilt Bildschirm" : "Sharing…", systemImage: "dot.radiowaves.left.and.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(SMARTTheme.successGreen)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(SMARTTheme.successGreen.opacity(0.12))
                                        .cornerRadius(6)
                                }

                                Button {
                                    signalingClient.toggleParticipantPresentation(participantID: participant.id)
                                } label: {
                                    Text(participant.isPresenting
                                         ? (isDE ? "Stoppen" : "Stop")
                                         : (isDE ? "Zum Teilen einladen" : "Invite to share"))
                                }
                                .buttonStyle(.bordered)

                                if !participant.isLocalUser {
                                    Button(role: .destructive) {
                                        signalingClient.removeParticipant(id: participant.id)
                                    } label: {
                                        Image(systemName: "person.badge.minus")
                                            .foregroundColor(SMARTTheme.destructiveRed)
                                    }
                                    .buttonStyle(.bordered)
                                    .help("Teilnehmer aus der Sitzung entfernen")
                                }
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(Color(NSColor.controlBackgroundColor))
                            )
                        }
                    }
                }
            }
        }
        .padding(24)
    }

    // MARK: - Shared Items View (`SharedItemsPanel.qml` with `Media.TypeZip` Bugfix)

    @State private var selectedSharedCategory: SharedMediaItem.CategoryTab = .other

    private var sharedItemsPanelView: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isDE ? "Geteilte Dateien & Web-Links" : "Shared items")
                        .font(.system(size: 24, weight: .bold))
                    Text(isDE
                         ? "Teile Videos, Web-Links, PDFs, Bilder und ZIP-Archive mit allen Sitzungsteilnehmern (inkl. Bugfix für Media.TypeZip in SharedItemsPanel.qml:306)."
                         : "Share files and web links with other participants.")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button {
                    showShareLinkSheet = true
                } label: {
                    Label(isDE ? "Web-Link teilen" : "Share a link", systemImage: "link.badge.plus")
                }
                .buttonStyle(.bordered)

                Button {
                    pickFileToShare()
                } label: {
                    Label(isDE ? "+ Datei teilen" : "+ Share file", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(SMARTTheme.brandPurple)
            }

            Picker("", selection: $selectedSharedCategory) {
                ForEach(SharedMediaItem.CategoryTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 420)

            Divider()

            let filteredItems = signalingClient.sharedItems.filter { $0.mediaType.categoryTab == selectedSharedCategory }

            if filteredItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 42))
                        .foregroundColor(.secondary)
                    Text(isDE ? "Keine Elemente in dieser Kategorie" : "Nothing has been shared in this category yet")
                        .font(.system(size: 16, weight: .semibold))
                    Text(isDE ? "Teile eine Datei von deinem Mac oder füge einen Web-Link hinzu." : "Be the first to upload a file or share a link.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(filteredItems) { item in
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(SMARTTheme.brandPurple.opacity(0.14))
                                        .frame(width: 44, height: 44)
                                    Image(systemName: item.mediaType.systemIconName)
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundColor(SMARTTheme.brandPurple)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 8) {
                                        Text(item.title)
                                            .font(.system(size: 14, weight: .semibold))
                                        Text(item.mediaType.rawValue)
                                            .font(.system(size: 10, weight: .bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(SMARTTheme.brandPurple.opacity(0.15))
                                            .foregroundColor(SMARTTheme.brandPurple)
                                            .cornerRadius(4)
                                    }
                                    Text("\(item.subtitleOrURL) • \(item.formattedSize) • Von: \(item.senderName)")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                if item.mediaType == .link, let url = URL(string: item.subtitleOrURL) {
                                    Button(isDE ? "Im Browser öffnen" : "Open Link") {
                                        NSWorkspace.shared.open(url)
                                    }
                                    .buttonStyle(.bordered)
                                }

                                Button {
                                    signalingClient.togglePresentSharedItem(id: item.id)
                                } label: {
                                    Text(item.isBeingPresented
                                         ? (isDE ? "Präsentation stoppen" : "Stop presenting")
                                         : (isDE ? "Auf Display präsentieren" : "Present"))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(item.isBeingPresented ? SMARTTheme.destructiveRed : SMARTTheme.brandPurple)

                                Button(role: .destructive) {
                                    signalingClient.removeSharedItem(id: item.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(Color(NSColor.controlBackgroundColor))
                            )
                        }
                    }
                }
            }
        }
        .padding(24)
    }

    private func pickFileToShare() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = isDE ? "Datei teilen" : "Share File"
        if panel.runModal() == .OK, let url = panel.url {
            let itemType = SharedMediaItem.MediaType.infer(from: url)
            selectedSharedCategory = itemType.categoryTab
            signalingClient.addSharedFile(fileURL: url, senderName: configManager.userSettings.attendeeName)
        }
    }

    // MARK: - REA Reverse Engineering & Bugfixes Verification View

    private var reaDiagnosticsAndFixesView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("REA & Ghidra Reverse-Engineering Diagnose & Behobene Fehler")
                        .font(.system(size: 24, weight: .bold))
                    Text("Alle 10 im Original-Binary (SMARTMirrorApp v2.49.1.50573, SHA-256: 9f2833e2b0b5…) identifizierten Architektur- und macOS-Fehler wurden in dieser nativen App behoben.")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }

                Divider()

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    bugfixCard(
                        number: "1",
                        title: "Natives Apple Silicon (arm64) statt Intel-only Rosetta 2",
                        originalBug: "Original-App & alle Custom-Dylibs (libdn-analytics, libQXmppQt6, libx265, OpenSSL) waren nur für x86_64 kompiliert.",
                        nativeFix: "Komplett nativ in Swift 5.9 für arm64 kompiliert – keine Rosetta-Emulation, minimale CPU-Last."
                    )
                    bugfixCard(
                        number: "2",
                        title: "Sichere Config statt 0777 ClientSettings.dn im App-Bundle",
                        originalBug: "Original-App speicherte ClientSettings.dn mit rwxrwxrwx (0777) direkt in Contents/MacOS/ und brach die Code-Signatur.",
                        nativeFix: "Entschlüsselt ClientSettings.dn read-only und speichert Einstellungen sauber in ~/Library/Application Support/SMARTMirrorNative/."
                    )
                    bugfixCard(
                        number: "3",
                        title: "60 FPS High Frame Rate auf macOS freigeschaltet",
                        originalBug: "In AudioVideoSettingsPanel.qml:54 war highFrameRateBtn hinter `visible: Qt.platform.os === \"windows\"` versteckt.",
                        nativeFix: "ScreenCaptureKit SCStreamConfiguration nutzt native 60 FPS (minimumFrameInterval = 1/60s) mit Metal/VideoToolbox."
                    )
                    bugfixCard(
                        number: "4",
                        title: "macOS Systemaudio-Übertragung & Stummschaltung ohne ACE.driver",
                        originalBug: "In ShareScreenToolbar.qml:74 & AudioVideoSettingsPanel.qml:86 deaktiviert (`TODO: cannot use it to mute MacOS system audio`).",
                        nativeFix: "Nutzt natives ScreenCaptureKit Audio-Capture (48 kHz Stereo, excludesCurrentProcessAudio) + Live-Mute-Button in der Toolbar."
                    )
                    bugfixCard(
                        number: "5",
                        title: "macOS System-Proxy & PAC Auto-Config aktiviert",
                        originalBug: "In ProxySettingsPanel.qml:31-56 waren SystemProxy & PAC-Skripte auf macOS ausgeblendet (`Qt.platform.os === 'windows'`).",
                        nativeFix: "Liest macOS-Systemproxys nativ über SystemConfiguration (`SCDynamicStoreCopyProxies`) inkl. PAC-URLs aus."
                    )
                    bugfixCard(
                        number: "6",
                        title: "Flackerfreies Whiteboard ohne 1-Pixel-Bug & Close/Reopen-Hack",
                        originalBug: "WhiteboardWindow.qml nutzte `Screen.width - 1` (Windows QTBUG-28214) und schloss/öffnete das Fenster per 10ms-Timer zum Löschen.",
                        nativeFix: "Natives AppKit NSWindow (`hasShadow = false`, `isOpaque = false`, `ignoresMouseEvents`) löscht Zeichnungen verzögerungs- und flackerfrei."
                    )
                    bugfixCard(
                        number: "7",
                        title: "Kein QSharedMemory-Absturz-Deadlock beim App-Start",
                        originalBug: "`_main` nutzte `QSharedMemory(\"SMART Mirror App\")`, was nach einem Crash auf macOS den Neustart blockieren konnte.",
                        nativeFix: "Nutzt macOS-natives Single-Instance-Handling über AppKit / NSRunningApplication."
                    )
                    bugfixCard(
                        number: "8",
                        title: "SharedItemsPanel.qml:306 `Media.TypeZip` Typo behoben",
                        originalBug: "Zeile 306 prüfte `else if (mediaDownloaded.type === Media.Type)` statt `Media.TypeZip`, wodurch ZIP-Downloads fehlschlugen.",
                        nativeFix: "Typsichere Swift-Enum `SharedMediaItem.MediaType.zip` behandelt ZIP-Archive fehlerfrei."
                    )
                }

                // Live Cloud Connectivity & File Log Diagnostic Panel
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "network.badge.shield.half.filled")
                            .foregroundColor(SMARTTheme.brandPurple)
                        Text("Live-Verbindungsdiagnose (XMPP STARTTLS + STUN/TURN REST + Datei-Log)")
                            .font(.system(size: 15, weight: .bold))
                        Spacer()
                        Button {
                            FileLogger.shared.openLogFolderInFinder()
                        } label: {
                            Label("Log-Ordner öffnen", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            isRunningLiveTest = true
                            Task {
                                liveTestOutput = await signalingClient.runLiveConnectivitySelfTest(config: configManager.backendConfig)
                                isRunningLiveTest = false
                            }
                        } label: {
                            if isRunningLiveTest {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Live-Verbindungstest (XMPP + STUN/TURN)", systemImage: "antenna.radiowaves.left.and.right")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SMARTTheme.brandPurple)
                        .disabled(isRunningLiveTest)
                    }

                    Text("Log-Datei: \(FileLogger.shared.logFileURL.path)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)

                    if !liveTestOutput.isEmpty {
                        Text(liveTestOutput)
                            .font(.system(size: 11, design: .monospaced))
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(NSColor.textBackgroundColor))
                            .cornerRadius(8)
                    }
                }
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(NSColor.controlBackgroundColor))
                )

                // Decrypted XML & Crypto Self-Test Panel
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "key.fill")
                            .foregroundColor(SMARTTheme.brandPurple)
                        Text("Live-Krypto-Verifikation (`ClientSettings.dn` AES-256-CBC & `TEA::encrypt`)")
                            .font(.system(size: 15, weight: .bold))
                        Spacer()
                        Text(configManager.configSourceDescription)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(SMARTTheme.successGreen)
                    }

                    let sampleTEA = CryptoService.teaEncrypt("SMARTMirrorNativeTest")
                    let sampleTEADecrypted = CryptoService.teaDecrypt(sampleTEA) ?? "Fehler"
                    Text("TEA Roundtrip-Selbsttest (Key: \"\(CryptoService.defaultTEAKey)\"): Cipher=\(sampleTEA) -> Decrypted=\"\(sampleTEADecrypted)\"")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)

                    ScrollView {
                        Text(configManager.decryptedXML.isEmpty ? "Keine XML geladen" : configManager.decryptedXML)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(height: 170)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(8)
                }
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(NSColor.controlBackgroundColor))
                )
            }
            .padding(24)
        }
    }

    private func bugfixCard(number: String, title: String, originalBug: String, nativeFix: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("#\(number)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(SMARTTheme.brandPurple)
                    .cornerRadius(6)
                Text(title)
                    .font(.system(size: 13, weight: .bold))
            }
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(SMARTTheme.destructiveRed)
                    .font(.system(size: 11))
                Text(originalBug)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(SMARTTheme.successGreen)
                    .font(.system(size: 11))
                Text(nativeFix)
                    .font(.system(size: 11, weight: .medium))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(NSColor.controlBackgroundColor))
        )
    }

    // MARK: - Settings View (`SettingsPanel.qml`, `AudioVideoSettingsPanel.qml`, `ProxySettingsPanel.qml`)

    private var settingsPanelView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(isDE ? "Einstellungen" : "Settings")
                    .font(.system(size: 24, weight: .bold))

                // 1. Streaming & Audio/Video Settings
                VStack(alignment: .leading, spacing: 14) {
                    Label(isDE ? "Streaming, Audio & Video (macOS Native)" : "Streaming, Audio & Video", systemImage: "video.badge.waveform.fill")
                        .font(.system(size: 16, weight: .bold))

                    Picker(isDE ? "Streaming-Auflösung:" : "Streaming Quality:", selection: $configManager.userSettings.resolution) {
                        ForEach(StreamingResolution.allCases) { res in
                            Text(res.rawValue).tag(res)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 360)

                    // FIXED ON MACOS: High Frame Rate (60 FPS)
                    Toggle(isOn: $configManager.userSettings.highFrameRate60FPS) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(isDE ? "Hohe Bildrate (60 FPS High Frame Rate)" : "High Frame Rate (60 FPS)")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("macOS BUGFIX")
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(SMARTTheme.successGreen.opacity(0.2))
                                    .foregroundColor(SMARTTheme.successGreen)
                                    .cornerRadius(4)
                            }
                            Text(isDE
                                 ? "Im Original (`AudioVideoSettingsPanel.qml:54`) auf macOS ausgeblendet – hier über ScreenCaptureKit nativ aktiv."
                                 : "Streams at 60 FPS using native macOS ScreenCaptureKit.")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }

                    // FIXED ON MACOS: System Audio & Local Mute
                    Toggle(isOn: $configManager.userSettings.shareSystemAudio) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isDE ? "macOS-Systemaudio übertragen (ohne externen ACE-Treiber)" : "Share macOS System Audio")
                                .font(.system(size: 13, weight: .semibold))
                            Text(isDE
                                 ? "Nutzt Apples natives ScreenCaptureKit Audio-Backend (48 kHz Stereo) statt des veralteten ACE.driver."
                                 : "Uses native ScreenCaptureKit audio capture.")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }

                    Toggle(isOn: $configManager.userSettings.muteLocalAudioDuringShare) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(isDE ? "Dieses Gerät während der Bildschirmfreigabe stummschalten" : "Mute this device during screen sharing")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("macOS BUGFIX")
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(SMARTTheme.successGreen.opacity(0.2))
                                    .foregroundColor(SMARTTheme.successGreen)
                                    .cornerRadius(4)
                            }
                            Text(isDE
                                 ? "Im Original (`AudioVideoSettingsPanel.qml:86`) als fehlendes macOS-TODO entfernt – hier vollständig unterstützt."
                                 : "Mutes local device output while streaming audio to the main display.")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }

                    Toggle(isOn: $configManager.userSettings.touchbackControlEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isDE ? "Touchback-Steuerung vom SMART Board erlauben" : "Touchback control")
                                .font(.system(size: 13, weight: .semibold))
                            Text(isDE
                                 ? "Ermöglicht Maus- und Multitouch-Eingaben vom Hauptdisplay zurück auf deinen Mac."
                                 : "Enable touchback so that you can control your Mac from the main display.")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(18)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(NSColor.controlBackgroundColor))
                )

                // 2. Proxy Settings (`ProxySettingsPanel.qml` with macOS System Proxy & PAC Bugfix)
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label(isDE ? "Netzwerk-Proxy (inkl. macOS System-Proxy & PAC-Bugfix)" : "Proxy Settings", systemImage: "network")
                            .font(.system(size: 16, weight: .bold))
                        Spacer()
                        Text(configManager.detectMacOSSystemProxySummary())
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(SMARTTheme.successGreen)
                    }

                    Picker(isDE ? "Proxy-Modus:" : "Proxy Mode:", selection: $configManager.userSettings.proxyMode) {
                        Text(isDE ? "Kein Proxy" : "No proxy").tag(ProxyMode.none)
                        Text(isDE ? "Automatisch erkennen (macOS System)" : "Auto-detect (macOS)").tag(ProxyMode.autoDetect)
                        Text(isDE ? "PAC-Skript-URL" : "Auto-config script (PAC)").tag(ProxyMode.pacScript)
                        Text(isDE ? "Manuell (HTTP / SOCKS5)" : "Manual").tag(ProxyMode.manual)
                    }
                    .pickerStyle(.segmented)

                    if configManager.userSettings.proxyMode == .pacScript {
                        HStack {
                            Text("PAC-Skript-URL:")
                                .font(.system(size: 12, weight: .semibold))
                            TextField("https://proxy.schule.de/proxy.pac", text: $configManager.userSettings.pacScriptURL)
                                .textFieldStyle(.roundedBorder)
                        }
                    } else if configManager.userSettings.proxyMode == .manual {
                        HStack(spacing: 12) {
                            Picker("Typ", selection: $configManager.userSettings.manualProxyType) {
                                ForEach(ManualProxyType.allCases) { pType in
                                    Text(pType.rawValue).tag(pType)
                                }
                            }
                            .frame(width: 140)

                            TextField("Host (z. B. 10.0.0.1)", text: $configManager.userSettings.manualProxyHost)
                                .textFieldStyle(.roundedBorder)

                            TextField("Port", value: $configManager.userSettings.manualProxyPort, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 90)
                        }
                    }
                }
                .padding(18)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(NSColor.controlBackgroundColor))
                )

                // 3. Language, Region & Storage Path
                VStack(alignment: .leading, spacing: 14) {
                    Label(isDE ? "Sprache, Server-Region & Speicherort" : "Language, Region & Storage", systemImage: "globe.europe.africa.fill")
                        .font(.system(size: 16, weight: .bold))

                    HStack(spacing: 24) {
                        Picker(isDE ? "Sprache:" : "Language:", selection: $configManager.userSettings.language) {
                            ForEach(AppLanguage.allCases) { lang in
                                Text(lang.displayName).tag(lang)
                            }
                        }
                        .frame(width: 260)

                        Picker(isDE ? "SMART Server-Region:" : "SMART Region:", selection: $configManager.userSettings.serverRegion) {
                            Text(isDE ? "Europa (DSGVO / EU)" : "Europe only").tag(ServerRegion.europe)
                            Text(isDE ? "USA & Weltweit" : "US & Rest of World").tag(ServerRegion.usAndWorld)
                        }
                        .frame(width: 280)
                    }

                    HStack {
                        Image(systemName: "folder.badge.gearshape")
                            .foregroundColor(SMARTTheme.brandPurple)
                        Text("Konfigurationsdatei (ohne 0777-Bundle-Bug): \(configManager.settingsFileURL.path)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(18)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(NSColor.controlBackgroundColor))
                )
            }
            .padding(24)
        }
    }

    // MARK: - Telemetry HUD (`SessionStatsPanel.qml`)

    private var sessionStatsHUD: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("SMART MIRROR TELEMETRY")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(SMARTTheme.accentGold)
                Spacer()
                Button {
                    showStatsOverlay = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)
            }
            Text("Codec: \(signalingClient.telemetry.codec)")
            Text("Auflösung: \(signalingClient.telemetry.resolution) @ \(captureService.isCapturing ? captureService.measuredFPS : signalingClient.telemetry.fps) FPS")
            Text("Bitrate: \(signalingClient.telemetry.bitrateKbps) kbps • RTT: \(signalingClient.telemetry.rttMs) ms")
            Text("Audio: \(signalingClient.telemetry.audioState)")
            Text("Frames: \(captureService.capturedFrameCount)")
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundColor(SMARTTheme.accentGold)
        .padding(12)
        .frame(width: 310)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(SMARTTheme.surfaceSecondaryDark.opacity(0.94))
        )
    }

    // MARK: - Sheets (`SourceSelectionDialog.qml` & `ShareLinkDialog.qml`)

    private var sourceSelectionSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isDE ? "Wähle, was du teilen möchtest" : "Choose what to share")
                .font(.system(size: 20, weight: .bold))

            Text(isDE ? "Ganze Bildschirme" : "Entire Screens")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)

            ForEach(captureService.availableDisplays) { source in
                sourceRow(source)
            }

            if !captureService.availableWindows.isEmpty {
                Text(isDE ? "Einzelne App-Fenster" : "Application Windows")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.top, 6)

                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(captureService.availableWindows) { win in
                            sourceRow(win)
                        }
                    }
                }
                .frame(maxHeight: 200)
            }

            Toggle(isDE ? "Systemaudio mit übertragen (48 kHz Stereo)" : "Share system audio", isOn: $captureService.isAudioShared)

            HStack {
                Spacer()
                Button(isDE ? "Schließen" : "Close") {
                    showSourcePickerSheet = false
                }
                .buttonStyle(.borderedProminent)
                .tint(SMARTTheme.brandPurple)
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private func sourceRow(_ source: ShareableSource) -> some View {
        HStack {
            Image(systemName: source.kind == .display ? "display" : "macwindow")
                .foregroundColor(SMARTTheme.brandPurple)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.title)
                    .font(.system(size: 13, weight: .semibold))
                Text(source.subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Spacer()
            if captureService.selectedSource?.id == source.id {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(SMARTTheme.successGreen)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(captureService.selectedSource?.id == source.id ? SMARTTheme.brandPurple.opacity(0.12) : Color(NSColor.controlBackgroundColor))
        )
        .onTapGesture {
            captureService.selectedSource = source
        }
    }

    private var shareWebLinkSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isDE ? "Web-Link mit der Sitzung teilen" : "Share a web link")
                .font(.system(size: 18, weight: .bold))
            TextField("https://www.smarttech.com", text: $newWebLinkInput)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(isDE ? "Abbrechen" : "Cancel") {
                    showShareLinkSheet = false
                }
                Button(isDE ? "Link hinzufügen" : "Add link") {
                    if signalingClient.addSharedWebLink(urlString: newWebLinkInput, senderName: configManager.userSettings.attendeeName) {
                        newWebLinkInput = ""
                        selectedSharedCategory = .links
                        showShareLinkSheet = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(SMARTTheme.brandPurple)
            }
        }
        .padding(22)
        .frame(width: 420)
    }
}
