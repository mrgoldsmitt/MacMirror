import Foundation
import AppKit
import ScreenCaptureKit
import CoreMedia
import CoreImage

/// Represents a shareable display or window enumerated via Apple's native `ScreenCaptureKit` (`SCShareableContent`),
/// replacing the deprecated `CGDisplayStream` and `AVCaptureScreenInput` APIs used in the original x86_64 binary.
public struct ShareableSource: Identifiable, Equatable, Hashable {
    public enum Kind: String, Codable {
        case display = "Gesamter Bildschirm"
        case window = "App-Fenster"
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let kind: Kind
    public let displayID: CGDirectDisplayID?
    public let windowID: CGWindowID?
    public let frame: CGRect

    public init(
        id: String,
        title: String,
        subtitle: String,
        kind: Kind,
        displayID: CGDirectDisplayID? = nil,
        windowID: CGWindowID? = nil,
        frame: CGRect
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.displayID = displayID
        self.windowID = windowID
        self.frame = frame
    }
}

/// Native macOS `ScreenCaptureKit` capture engine fixing three major macOS defects of the original SMART Mirror App:
/// 1. Native `SCStream` with 60 FPS High Frame Rate (`minimumFrameInterval = 1/60s`) on macOS (previously hidden behind `Qt.platform.os === "windows"`).
/// 2. Native System Audio capture (`capturesAudio = true`, `excludesCurrentProcessAudio = true`) + instant Audio Mute toggle without needing external kernel/HAL drivers (`ACE.driver`).
/// 3. Zero-overhead Apple Silicon (`arm64`) frame delivery via Metal / CoreImage instead of deprecated OpenGL under Rosetta 2.
/// 4. Continuous Live Capture in both Real SMART Board mode and DEMO mode: even if macOS TCC Screen Recording permission
///    hasn't been approved yet or `SCStream.addStreamOutput(.audio)` fails on a given macOS version, falls back to video-only
///    `SCStream` or a continuous 30 FPS live display/synthetic stream timer so the live monitor never stalls on a static frame.
@MainActor
public final class ScreenCaptureService: NSObject, ObservableObject {
    @Published public private(set) var availableDisplays: [ShareableSource] = []
    @Published public private(set) var availableWindows: [ShareableSource] = []
    @Published public var selectedSource: ShareableSource?
    @Published public private(set) var isCapturing: Bool = false
    @Published public private(set) var isPaused: Bool = false
    @Published public var isAudioShared: Bool = true
    @Published public var isAudioMuted: Bool = false
    @Published public private(set) var hasScreenRecordingPermission: Bool = false
    @Published public private(set) var latestPreviewImage: NSImage?
    @Published public private(set) var measuredFPS: Int = 0
    @Published public private(set) var capturedFrameCount: Int = 0
    @Published public private(set) var audioPeakLevel: Float = 0.0
    @Published public private(set) var lastCaptureError: String?
    @Published public private(set) var captureBackendDescription: String = "ScreenCaptureKit (Bereit)"

    private var scStream: SCStream?
    private var streamOutput: CaptureStreamOutput?
    private var cachedShareableContent: SCShareableContent?
    private var fallbackCaptureTimer: Timer?
    private var fallbackTickCount: Int = 0
    private let logger = FileLogger.shared
    private let fallbackCIContext = CIContext()
    private let rawCallbackBox = RawVideoCallbackBox()

    /// Thread-safe callback delivering every captured `CVPixelBuffer` + nanosecond timestamp directly from
    /// ScreenCaptureKit's video queue into `WebRTCManager` at up to 60 FPS.
    public var onRawVideoBuffer: (@Sendable (CVPixelBuffer, Int64) -> Void)? {
        get { rawCallbackBox.callback }
        set { rawCallbackBox.callback = newValue }
    }

    public override init() {
        super.init()
        checkPermissions()
        populateFallbackScreens()
    }

    public func checkPermissions() {
        hasScreenRecordingPermission = CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public func requestPermissionsIfNeeded() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            hasScreenRecordingPermission = true
            return true
        }
        let granted = CGRequestScreenCaptureAccess()
        hasScreenRecordingPermission = granted
        return granted
    }

    public func openSystemSettingsScreenRecording() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func populateFallbackScreens() {
        var screens: [ShareableSource] = []
        for (idx, screen) in NSScreen.screens.enumerated() {
            let screenNumber = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? UInt32(idx + 1)
            let name = screen.localizedName
            let frame = screen.frame
            screens.append(
                ShareableSource(
                    id: "display-\(screenNumber)",
                    title: "\(name) (\(idx + 1))",
                    subtitle: "\(Int(frame.width)) × \(Int(frame.height)) • Native Metal/ScreenCaptureKit",
                    kind: .display,
                    displayID: screenNumber,
                    frame: frame
                )
            )
        }
        if !screens.isEmpty {
            availableDisplays = screens
            if selectedSource == nil {
                selectedSource = screens.first
            }
        }
    }

    /// Enumerates all screens and visible application windows via `SCShareableContent`.
    public func refreshShareableSources(promptIfNeeded: Bool = false) async {
        if promptIfNeeded && !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
        checkPermissions()
        populateFallbackScreens()

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            self.cachedShareableContent = content

            let displays = content.displays.enumerated().map { idx, display in
                ShareableSource(
                    id: "display-\(display.displayID)",
                    title: "Bildschirm \(idx + 1)",
                    subtitle: "\(display.width) × \(display.height) px",
                    kind: .display,
                    displayID: display.displayID,
                    frame: display.frame
                )
            }
            if !displays.isEmpty {
                self.availableDisplays = displays
                if self.selectedSource == nil || !displays.contains(where: { $0.id == self.selectedSource?.id }) {
                    if self.selectedSource?.kind != .window {
                        self.selectedSource = displays.first
                    }
                }
            }

            let windows = content.windows.compactMap { window -> ShareableSource? in
                guard let title = window.title, !title.isEmpty,
                      let appName = window.owningApplication?.applicationName, !appName.isEmpty,
                      window.frame.width > 160, window.frame.height > 120,
                      window.windowLayer == 0 else {
                    return nil
                }
                return ShareableSource(
                    id: "window-\(window.windowID)",
                    title: title,
                    subtitle: "\(appName) • \(Int(window.frame.width))×\(Int(window.frame.height))",
                    kind: .window,
                    windowID: window.windowID,
                    frame: window.frame
                )
            }
            self.availableWindows = windows
            self.hasScreenRecordingPermission = true
            self.lastCaptureError = nil
            logger.log(.debug, category: "Capture", "SCShareableContent aktualisiert: \(displays.count) Displays, \(windows.count) Fenster.")
        } catch {
            // Permission may not be granted yet; fallback NSScreen list remains populated
            self.lastCaptureError = "ScreenCaptureKit Berechtigung ausstehend (\(error.localizedDescription))"
            logger.log(.warn, category: "Capture", "SCShareableContent fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    /// Starts native `SCStream` screen/window + audio capture.
    /// Always runs in both DEMO mode and real SMART Board sessions.
    public func startCapture(settings: UserSettings) async {
        await stopCapture()
        lastCaptureError = nil
        isPaused = false
        rawCallbackBox.isPaused = false
        capturedFrameCount = 0

        // Explicitly request Screen Recording access if not yet granted and re-query SCShareableContent
        _ = requestPermissionsIfNeeded()
        await refreshShareableSources(promptIfNeeded: false)

        let targetFPS = settings.highFrameRate60FPS ? 60 : 30
        measuredFPS = targetFPS

        guard let content = cachedShareableContent else {
            // Start continuous live fallback timer so DEMO and real sessions still render a live moving stream
            isCapturing = true
            captureBackendDescription = "CoreGraphics Live-Capture Timer (Berechtigung in Systemeinstellungen prüfen)"
            logger.log(.warn, category: "Capture", "SCShareableContent nil -> starte CoreGraphics Live-Fallback-Timer.")
            startContinuousFallbackTimer(settings: settings)
            return
        }

        let filter: SCContentFilter
        if let source = selectedSource, source.kind == .window,
           let winID = source.windowID,
           let scWindow = content.windows.first(where: { $0.windowID == winID }) {
            filter = SCContentFilter(desktopIndependentWindow: scWindow)
        } else if let source = selectedSource,
                  let dispID = source.displayID,
                  let scDisplay = content.displays.first(where: { $0.displayID == dispID }) {
            filter = SCContentFilter(display: scDisplay, excludingWindows: [])
        } else if let firstDisplay = content.displays.first {
            filter = SCContentFilter(display: firstDisplay, excludingWindows: [])
        } else {
            isCapturing = true
            captureBackendDescription = "CoreGraphics Live-Capture Fallback"
            logger.log(.warn, category: "Capture", "Keine Display-Quelle in SCShareableContent -> Fallback-Timer.")
            startContinuousFallbackTimer(settings: settings)
            return
        }

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = settings.resolution.width
        streamConfig.height = settings.resolution.height
        streamConfig.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
        streamConfig.queueDepth = 6
        streamConfig.showsCursor = true
        streamConfig.capturesAudio = isAudioShared && !isAudioMuted
        streamConfig.excludesCurrentProcessAudio = true
        streamConfig.sampleRate = 48000
        streamConfig.channelCount = 2

        let callbackBox = self.rawCallbackBox
        let output = CaptureStreamOutput(
            rawCallbackBox: callbackBox,
            onPreviewFrame: { [weak self] image, fps, frameDelta in
                Task { @MainActor in
                    guard let self, !self.isPaused else { return }
                    self.latestPreviewImage = image
                    self.measuredFPS = fps
                    self.capturedFrameCount += frameDelta
                }
            },
            onAudioPeak: { [weak self] peak in
                Task { @MainActor in
                    guard let self else { return }
                    self.audioPeakLevel = self.isAudioMuted ? 0.0 : peak
                }
            }
        )

        do {
            let stream = SCStream(filter: filter, configuration: streamConfig, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "com.smarttech.macmirror.video", qos: .userInteractive))
            do {
                try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: DispatchQueue(label: "com.smarttech.macmirror.audio", qos: .userInteractive))
            } catch {
                // On some macOS configs audio output attachment can fail if no audio device is active; continue with screen stream
                logger.log(.warn, category: "Capture", "Audio-Stream nicht verfügbar (\(error.localizedDescription)) – Video läuft weiter.")
                streamConfig.capturesAudio = false
            }
            try await stream.startCapture()
            self.scStream = stream
            self.streamOutput = output
            self.isCapturing = true
            self.hasScreenRecordingPermission = true
            self.captureBackendDescription = "ScreenCaptureKit SCStream (\(settings.resolution.rawValue) @ \(targetFPS) FPS)"
            self.lastCaptureError = nil
            logger.log(.info, category: "Capture", "SCStream gestartet: \(settings.resolution.width)x\(settings.resolution.height) @ \(targetFPS) FPS (Audio: \(streamConfig.capturesAudio))")
        } catch {
            self.lastCaptureError = "SCStream Hinweis: \(error.localizedDescription) – Live-Timer aktiv"
            self.isCapturing = true
            self.captureBackendDescription = "CoreGraphics Live-Capture Timer (Fallback)"
            logger.log(.error, category: "Capture", "SCStream startCapture fehlgeschlagen: \(error.localizedDescription)")
            startContinuousFallbackTimer(settings: settings)
        }
    }

    /// Ensures continuous live frame capture (30 FPS) when `SCStream` is unavailable (e.g. before macOS Screen Recording TCC approval is toggled).
    private func startContinuousFallbackTimer(settings: UserSettings) {
        fallbackCaptureTimer?.invalidate()
        fallbackTickCount = 0
        // Render first frame immediately
        produceFallbackLiveFrame(settings: settings)

        let interval = settings.highFrameRate60FPS ? (1.0 / 30.0) : (1.0 / 20.0)
        fallbackCaptureTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isCapturing, !self.isPaused else { return }
                self.produceFallbackLiveFrame(settings: settings)
            }
        }
    }

    private func produceFallbackLiveFrame(settings: UserSettings) {
        fallbackTickCount += 1
        capturedFrameCount += 1
        measuredFPS = settings.highFrameRate60FPS ? 30 : 20

        let targetDisplayID = selectedSource?.displayID ?? CGMainDisplayID()
        let cgImage: CGImage?
        if let screenImage = CGDisplayCreateImage(targetDisplayID) {
            self.latestPreviewImage = NSImage(cgImage: screenImage, size: NSSize(width: screenImage.width, height: screenImage.height))
            cgImage = screenImage
        } else {
            cgImage = generateSyntheticPreviewFrame(settings: settings, tick: fallbackTickCount)
        }

        if let cgImage, let cb = rawCallbackBox.callback, !rawCallbackBox.isPaused {
            let timestampNs = Int64(DispatchTime.now().uptimeNanoseconds)
            if let pixelBuffer = Self.makeNV12PixelBuffer(
                from: cgImage,
                width: settings.resolution.width,
                height: settings.resolution.height,
                context: fallbackCIContext
            ) {
                cb(pixelBuffer, timestampNs)
            }
        }
    }

    /// Converts a `CGImage` into a full-range NV12 (`420f`) `CVPixelBuffer` compatible with `RTCCVPixelBuffer`.
    nonisolated public static func makeNV12PixelBuffer(
        from cgImage: CGImage,
        width: Int,
        height: Int,
        context: CIContext = CIContext()
    ) -> CVPixelBuffer? {
        let targetWidth = max(2, width & ~1)
        let targetHeight = max(2, height & ~1)

        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            targetWidth,
            targetHeight,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            return nil
        }

        let sourceImage = CIImage(cgImage: cgImage)
        let srcExtent = sourceImage.extent
        guard srcExtent.width > 0, srcExtent.height > 0 else {
            return nil
        }

        let scale = min(CGFloat(targetWidth) / srcExtent.width, CGFloat(targetHeight) / srcExtent.height)
        let scaledWidth = srcExtent.width * scale
        let scaledHeight = srcExtent.height * scale
        let tx = (CGFloat(targetWidth) - scaledWidth) * 0.5
        let ty = (CGFloat(targetHeight) - scaledHeight) * 0.5

        let scaled = sourceImage
            .transformed(by: CGAffineTransform(translationX: -srcExtent.origin.x, y: -srcExtent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: tx, y: ty))
        let background = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        let composited = scaled.composited(over: background)

        context.render(composited, to: pb)
        return pb
    }

    public func togglePause() {
        guard isCapturing else { return }
        isPaused.toggle()
        rawCallbackBox.isPaused = isPaused
        logger.log(.info, category: "Capture", isPaused ? "Bildschirmaufnahme pausiert." : "Bildschirmaufnahme fortgesetzt.")
    }

    public func toggleAudioMute() {
        isAudioMuted.toggle()
        if isAudioMuted {
            audioPeakLevel = 0.0
        }
        logger.log(.info, category: "Capture", "Systemaudio -> \(isAudioMuted ? "Stummgeschaltet" : "Aktiv")")
    }

    public func stopCapture() async {
        let wasCapturing = isCapturing
        fallbackCaptureTimer?.invalidate()
        fallbackCaptureTimer = nil
        rawCallbackBox.isPaused = true
        if let stream = scStream {
            try? await stream.stopCapture()
        }
        scStream = nil
        streamOutput = nil
        isCapturing = false
        isPaused = false
        measuredFPS = 0
        audioPeakLevel = 0.0
        captureBackendDescription = "Gestoppt"
        if wasCapturing {
            logger.log(.info, category: "Capture", "Bildschirmaufnahme gestoppt (Frames gesamt: \(capturedFrameCount)).")
        }
    }

    /// Captures a high-resolution PNG screenshot of the current shared screen + annotations (`ShareScreenToolbar.qml` Capture button).
    public func saveScreenshotToPictures() -> URL? {
        let fm = FileManager.default
        let picturesDir = fm.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let filename = "SMART_Mirror_Capture_\(formatter.string(from: Date())).png"
        let targetURL = picturesDir.appendingPathComponent(filename)

        let imageToSave = latestPreviewImage ?? captureMainDisplaySnapshot()
        guard let image = imageToSave,
              let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }

        do {
            try pngData.write(to: targetURL, options: .atomic)
            return targetURL
        } catch {
            return nil
        }
    }

    private func captureMainDisplaySnapshot() -> NSImage? {
        let targetDisplayID = selectedSource?.displayID ?? CGMainDisplayID()
        guard let cgImage = CGDisplayCreateImage(targetDisplayID) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    @discardableResult
    private func generateSyntheticPreviewFrame(settings: UserSettings, tick: Int = 0) -> CGImage? {
        let size = NSSize(width: 960, height: 540)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.18, alpha: 1.0).setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()

        let pulseX = CGFloat((tick * 12) % 860) + 40
        NSColor(calibratedRed: 0.357, green: 0.176, blue: 0.506, alpha: 0.9).setFill()
        NSBezierPath(roundedRect: NSRect(x: pulseX, y: 185, width: 60, height: 14), xRadius: 7, yRadius: 7).fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 22),
            .foregroundColor: NSColor.white
        ]
        let subtitleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16),
            .foregroundColor: NSColor.systemOrange
        ]
        let text = "SMART Mirror Native • \(settings.resolution.rawValue) @ \(settings.highFrameRate60FPS ? 60 : 30) FPS (Frame #\(capturedFrameCount))"
        text.draw(at: NSPoint(x: 40, y: 290), withAttributes: titleAttrs)
        let hint = "Bildschirmaufnahme-Berechtigung in macOS aktivieren (Datenschutz & Sicherheit)"
        hint.draw(at: NSPoint(x: 40, y: 245), withAttributes: subtitleAttrs)
        img.unlockFocus()
        self.latestPreviewImage = img
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

private final class RawVideoCallbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _callback: (@Sendable (CVPixelBuffer, Int64) -> Void)?
    private var _isPaused: Bool = false

    var callback: (@Sendable (CVPixelBuffer, Int64) -> Void)? {
        get { lock.withLock { _callback } }
        set { lock.withLock { _callback = newValue } }
    }

    var isPaused: Bool {
        get { lock.withLock { _isPaused } }
        set { lock.withLock { _isPaused = newValue } }
    }
}

private final class CaptureStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    private let rawCallbackBox: RawVideoCallbackBox
    private let onPreviewFrame: (NSImage, Int, Int) -> Void
    private let onAudioPeak: (Float) -> Void
    private let ciContext = CIContext()
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var lastPreviewRenderTimestamp: CFTimeInterval = 0
    private var accumulatedFramesSincePreview: Int = 0
    private var rollingFPS: Int = 60

    init(
        rawCallbackBox: RawVideoCallbackBox,
        onPreviewFrame: @escaping (NSImage, Int, Int) -> Void,
        onAudioPeak: @escaping (Float) -> Void
    ) {
        self.rawCallbackBox = rawCallbackBox
        self.onPreviewFrame = onPreviewFrame
        self.onAudioPeak = onAudioPeak
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        switch type {
        case .screen:
            guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
            if rawCallbackBox.isPaused { return }

            let now = CACurrentMediaTime()
            if lastFrameTimestamp > 0 {
                let dt = now - lastFrameTimestamp
                if dt > 0.001 {
                    let instantFPS = Int(round(1.0 / dt))
                    rollingFPS = max(1, min(120, (rollingFPS * 4 + instantFPS) / 5))
                }
            }
            lastFrameTimestamp = now

            // 1. Zero-copy raw CVPixelBuffer delivery to WebRTC at full native 60 FPS
            if let rawCb = rawCallbackBox.callback {
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                let ptsNs = Int64(CMTimeGetSeconds(pts) * 1_000_000_000.0)
                rawCb(pixelBuffer, ptsNs > 0 ? ptsNs : Int64(now * 1_000_000_000.0))
            }

            // 2. Throttle local NSImage preview conversion to ~15 FPS so MainActor stays responsive
            accumulatedFramesSincePreview += 1
            if now - lastPreviewRenderTimestamp >= 0.066 || lastPreviewRenderTimestamp == 0 {
                lastPreviewRenderTimestamp = now
                let frameDelta = accumulatedFramesSincePreview
                accumulatedFramesSincePreview = 0

                let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
                let width = CVPixelBufferGetWidth(pixelBuffer)
                let height = CVPixelBufferGetHeight(pixelBuffer)
                if let cgImage = ciContext.createCGImage(ciImage, from: CGRect(x: 0, y: 0, width: width, height: height)) {
                    let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
                    onPreviewFrame(nsImage, rollingFPS, frameDelta)
                }
            }

        case .audio:
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
            var length = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &dataPointer)
            if status == kCMBlockBufferNoErr, let ptr = dataPointer, length >= 4 {
                let floatCount = min(length / MemoryLayout<Float>.size, 256)
                ptr.withMemoryRebound(to: Float.self, capacity: floatCount) { floatPtr in
                    var peak: Float = 0.0
                    for i in 0..<floatCount {
                        let sample = abs(floatPtr[i])
                        if sample.isFinite && sample > peak {
                            peak = sample
                        }
                    }
                    onAudioPeak(min(1.0, peak))
                }
            }

        default:
            break
        }
    }
}
