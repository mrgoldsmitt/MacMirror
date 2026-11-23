import SwiftUI
import AppKit

/// The 5 authentic SMART Mirror whiteboard pen colors extracted from `WhiteboardWindow.qml` / `ShareScreenToolbar.qml`
/// and `colors_argb.json`:
/// - Black `#000000`
/// - Red `#ff001f`
/// - Blue `#5eb3e4`
/// - Green `#a7d186`
/// - Yellow `#ffd100`
public enum WhiteboardPenColor: String, CaseIterable, Identifiable {
    case black = "#000000"
    case red = "#ff001f"
    case blue = "#5eb3e4"
    case green = "#a7d186"
    case yellow = "#ffd100"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .black: return "Schwarz"
        case .red: return "Rot"
        case .blue: return "Blau"
        case .green: return "Grün"
        case .yellow: return "Gelb"
        }
    }

    public var swiftUIColor: Color {
        switch self {
        case .black: return Color(red: 0.05, green: 0.05, blue: 0.07)
        case .red: return Color(red: 1.0, green: 0.0, blue: 0.122)
        case .blue: return Color(red: 0.369, green: 0.702, blue: 0.894)
        case .green: return Color(red: 0.655, green: 0.820, blue: 0.525)
        case .yellow: return Color(red: 1.0, green: 0.820, blue: 0.0)
        }
    }
}

public enum WhiteboardTool: String, CaseIterable, Identifiable {
    case cursor = "Mauszeiger"
    case pen = "Stift"
    case eraser = "Radierer"

    public var id: String { rawValue }
}

public struct WhiteboardStroke: Identifiable, Equatable {
    public let id: UUID
    public var points: [CGPoint]
    public var color: WhiteboardPenColor
    public var lineWidth: CGFloat
    public var isEraser: Bool

    public init(
        id: UUID = UUID(),
        points: [CGPoint],
        color: WhiteboardPenColor,
        lineWidth: CGFloat = 5.0,
        isEraser: Bool = false
    ) {
        self.id = id
        self.points = points
        self.color = color
        self.lineWidth = lineWidth
        self.isEraser = isEraser
    }
}

/// Manages the native AppKit full-screen transparent `WhiteboardWindow` and floating top-center `ShareScreenToolbar` window.
///
/// **macOS Bugfixes over Original SMART Mirror App (`WhiteboardWindow.qml` & `ShareScreenWindowsContainer.qml`)**:
/// 1. Eliminates the 1-pixel window size shrink hack (`width: Screen.width - 1` for Windows OpenGL `QTBUG-28214`).
/// 2. Eliminates the macOS window close/reopen flicker hack (`whiteboardWindow.close(); timer 10ms -> whiteboardWindow.show()`)
///    by using a native Metal-backed AppKit `NSWindow` with `hasShadow = false`, `isOpaque = false`, `backgroundColor = .clear`.
/// 3. Dynamically toggles `ignoresMouseEvents = (activeTool == .cursor)` so the user can interact with all underlying macOS apps
///    while annotations remain visible on screen!
@MainActor
public final class WhiteboardOverlayController: ObservableObject {
    @Published public var activeTool: WhiteboardTool = .cursor {
        didSet {
            updateMousePassthrough()
        }
    }
    @Published public var selectedColor: WhiteboardPenColor = .red
    @Published public var strokeWidth: CGFloat = 5.0
    @Published public var strokes: [WhiteboardStroke] = []
    @Published public var currentStroke: WhiteboardStroke?
    @Published public private(set) var isOverlayVisible: Bool = false
    @Published public var lastScreenshotBanner: String?

    private var overlayWindow: NSWindow?
    private var toolbarWindow: NSPanel?

    public init() {}

    public func showOverlayAndToolbar(
        captureService: ScreenCaptureService,
        signalingClient: SignalingClient,
        onStopShare: @escaping () -> Void
    ) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let fullFrame = screen.frame

        // 1. Full-screen transparent Whiteboard NSWindow (NO 1px offset bug, NO shadow artifacts)
        if overlayWindow == nil {
            let win = NSWindow(
                contentRect: fullFrame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.level = .floating
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: WhiteboardCanvasOverlayView(controller: self))
            self.overlayWindow = win
        }

        overlayWindow?.setFrame(fullFrame, display: true)
        updateMousePassthrough()
        overlayWindow?.orderFrontRegardless()

        // 2. Floating Top-Center Presenter Toolbar (`ShareScreenToolbar.qml`)
        if toolbarWindow == nil {
            let toolbarWidth: CGFloat = 780
            let toolbarHeight: CGFloat = 68
            let originX = fullFrame.midX - (toolbarWidth / 2)
            let originY = fullFrame.maxY - toolbarHeight - 54

            let panel = NSPanel(
                contentRect: NSRect(x: originX, y: originY, width: toolbarWidth, height: toolbarHeight),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .statusBar
            panel.isMovableByWindowBackground = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(
                rootView: FloatingShareToolbarView(
                    controller: self,
                    captureService: captureService,
                    signalingClient: signalingClient,
                    onStopShare: onStopShare
                )
            )
            self.toolbarWindow = panel
        }

        toolbarWindow?.orderFrontRegardless()
        isOverlayVisible = true
    }

    public func hideOverlayAndToolbar() {
        overlayWindow?.orderOut(nil)
        toolbarWindow?.orderOut(nil)
        activeTool = .cursor
        isOverlayVisible = false
    }

    /// Instant, flicker-free canvas clear on macOS (without closing/reopening the window as the Qt app did).
    public func clearAllStrokes() {
        strokes.removeAll()
        currentStroke = nil
        overlayWindow?.invalidateShadow()
    }

    public func eraseStrokes(near point: CGPoint, radius: CGFloat = 24.0) {
        strokes.removeAll { stroke in
            stroke.points.contains { pt in
                hypot(pt.x - point.x, pt.y - point.y) <= radius
            }
        }
    }

    private func updateMousePassthrough() {
        overlayWindow?.ignoresMouseEvents = (activeTool == .cursor)
    }
}

/// Full-screen transparent SwiftUI Canvas rendered inside the borderless `WhiteboardWindow`.
public struct WhiteboardCanvasOverlayView: View {
    @ObservedObject var controller: WhiteboardOverlayController

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear
                    .contentShape(Rectangle())

                Canvas { context, _ in
                    for stroke in controller.strokes {
                        drawStroke(stroke, in: &context)
                    }
                    if let current = controller.currentStroke {
                        drawStroke(current, in: &context)
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            switch controller.activeTool {
                            case .cursor:
                                break
                            case .eraser:
                                controller.eraseStrokes(near: value.location)
                            case .pen:
                                if controller.currentStroke == nil {
                                    controller.currentStroke = WhiteboardStroke(
                                        points: [value.location],
                                        color: controller.selectedColor,
                                        lineWidth: controller.strokeWidth
                                    )
                                } else {
                                    controller.currentStroke?.points.append(value.location)
                                }
                            }
                        }
                        .onEnded { _ in
                            if let stroke = controller.currentStroke {
                                controller.strokes.append(stroke)
                                controller.currentStroke = nil
                            }
                        }
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }

    private func drawStroke(_ stroke: WhiteboardStroke, in context: inout GraphicsContext) {
        guard stroke.points.count >= 1 else { return }
        var path = Path()
        path.move(to: stroke.points[0])
        for pt in stroke.points.dropFirst() {
            path.addLine(to: pt)
        }
        context.stroke(
            path,
            with: .color(stroke.color.swiftUIColor),
            style: StrokeStyle(lineWidth: stroke.lineWidth, lineCap: .round, lineJoin: .round)
        )
    }
}

/// Reconstructed floating `ShareScreenToolbar.qml` top bar with macOS system audio mute enabled!
public struct FloatingShareToolbarView: View {
    @ObservedObject var controller: WhiteboardOverlayController
    @ObservedObject var captureService: ScreenCaptureService
    @ObservedObject var signalingClient: SignalingClient
    let onStopShare: () -> Void

    @State private var showColorPopover: Bool = false

    public var body: some View {
        HStack(spacing: 10) {
            // Drag handle & Session Badge
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white.opacity(0.6))
                Text("ID: \(signalingClient.activeSessionID.isEmpty ? "DEMO" : signalingClient.activeSessionID)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(red: 1.0, green: 0.82, blue: 0.0))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.08))
            .cornerRadius(6)

            // Stop Share Button (Destructive Red `#ad2d39`)
            Button(action: onStopShare) {
                Label("Teilen beenden", systemImage: "stop.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(red: 0.678, green: 0.176, blue: 0.224))
                    .cornerRadius(8)
            }
            .buttonStyle(.plain)

            // Pause / Resume Share Button
            Button(action: { captureService.togglePause() }) {
                Label(
                    captureService.isPaused ? "Fortsetzen" : "Pause",
                    systemImage: captureService.isPaused ? "play.fill" : "pause.fill"
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(captureService.isPaused ? Color.orange.opacity(0.85) : Color.white.opacity(0.12))
                .cornerRadius(8)
            }
            .buttonStyle(.plain)

            // FIXED ON MACOS: Sound / Audio Mute Button (removed in original QML with TODO comment!)
            Button(action: { captureService.toggleAudioMute() }) {
                Label(
                    captureService.isAudioMuted ? "Ton aus" : "Ton an",
                    systemImage: captureService.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(captureService.isAudioMuted ? Color.red.opacity(0.6) : Color.white.opacity(0.12))
                .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .help("macOS-Systemaudio im Stream stummschalten (Bugfix gegenüber Original-App)")

            Divider()
                .frame(height: 26)
                .background(Color.white.opacity(0.25))

            // Cursor Tool
            toolbarToolButton(
                title: "Maus",
                icon: "cursorarrow",
                isSelected: controller.activeTool == .cursor
            ) {
                controller.activeTool = .cursor
            }

            // Pen Tool + 5 SMART Colors
            HStack(spacing: 4) {
                toolbarToolButton(
                    title: "Stift",
                    icon: "pencil.tip",
                    isSelected: controller.activeTool == .pen
                ) {
                    controller.activeTool = .pen
                }

                HStack(spacing: 5) {
                    ForEach(WhiteboardPenColor.allCases) { penColor in
                        Circle()
                            .fill(penColor.swiftUIColor)
                            .frame(width: 16, height: 16)
                            .overlay(
                                Circle()
                                    .stroke(Color.white, lineWidth: controller.selectedColor == penColor ? 2.5 : 0.8)
                            )
                            .onTapGesture {
                                controller.selectedColor = penColor
                                controller.activeTool = .pen
                            }
                    }
                }
                .padding(.horizontal, 4)
            }

            // Eraser Tool
            toolbarToolButton(
                title: "Radierer",
                icon: "eraser.fill",
                isSelected: controller.activeTool == .eraser
            ) {
                controller.activeTool = .eraser
            }

            // Clear All Annotations
            Button(action: { controller.clearAllStrokes() }) {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .padding(8)
                    .background(Color.white.opacity(0.12))
                    .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .help("Alle Zeichnungen sofort ohne Fenster-Flackern löschen")

            // Screenshot Capture (`ic-capture-default.svg`)
            Button(action: {
                if let savedURL = captureService.saveScreenshotToPictures() {
                    controller.lastScreenshotBanner = "Gespeichert: \(savedURL.lastPathComponent)"
                }
            }) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .padding(8)
                    .background(Color.white.opacity(0.12))
                    .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .help("Screenshot in ~/Pictures speichern")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(red: 0.08, green: 0.09, blue: 0.14).opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
        )
    }

    private func toolbarToolButton(
        title: String,
        icon: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                isSelected
                    ? Color(red: 0.357, green: 0.176, blue: 0.506) // SMART Brand Purple `#5b2d81`
                    : Color.white.opacity(0.10)
            )
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }
}
