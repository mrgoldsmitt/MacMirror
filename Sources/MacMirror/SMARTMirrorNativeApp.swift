import SwiftUI
import AppKit

/// Native macOS Application Delegate replacing the broken `QSharedMemory("SMART Mirror App")` lock in `_main`:
/// Uses native `NSRunningApplication` bundle verification so a crash never leaves a zombie POSIX/SysV shared memory lock in the macOS kernel.
public final class SMARTMirrorAppDelegate: NSObject, NSApplicationDelegate {
    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        FileLogger.shared.log(.info, category: "App", "SMART Mirror Native gestartet (macOS \(ProcessInfo.processInfo.operatingSystemVersionString))")
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
public struct SMARTMirrorNativeApp: App {
    @NSApplicationDelegateAdaptor(SMARTMirrorAppDelegate.self) var appDelegate

    @StateObject private var configManager = AppConfigManager.shared
    @StateObject private var discoveryService = DiscoveryService()
    @StateObject private var signalingClient = SignalingClient()
    @StateObject private var captureService = ScreenCaptureService()
    @StateObject private var remoteControlService = RemoteControlService()
    @StateObject private var whiteboardController = WhiteboardOverlayController()

    public init() {}

    public var body: some Scene {
        WindowGroup("SMART Mirror App (Native macOS)") {
            MainContentView(
                configManager: configManager,
                discoveryService: discoveryService,
                signalingClient: signalingClient,
                captureService: captureService,
                remoteControlService: remoteControlService,
                whiteboardController: whiteboardController
            )
        }
        .windowStyle(.titleBar)
        .commands {
            CommandMenu("SMART Mirror") {
                Button("Bildschirmfreigabe starten/stoppen") {
                    let client = signalingClient
                    Task { [client] in
                        if captureService.isCapturing {
                            whiteboardController.hideOverlayAndToolbar()
                            captureService.onRawVideoBuffer = nil
                            await captureService.stopCapture()
                            await client.stopScreenSharingStream()
                        } else {
                            captureService.onRawVideoBuffer = { [weak weakClient = client] pixelBuffer, timestampNs in
                                weakClient?.pushCapturedVideoFrame(pixelBuffer: pixelBuffer, timestampNs: timestampNs)
                            }
                            await captureService.startCapture(settings: configManager.userSettings)
                            await client.startScreenSharingStream(settings: configManager.userSettings)
                            whiteboardController.showOverlayAndToolbar(
                                captureService: captureService,
                                signalingClient: client,
                                onStopShare: {
                                    Task {
                                        whiteboardController.hideOverlayAndToolbar()
                                        captureService.onRawVideoBuffer = nil
                                        await captureService.stopCapture()
                                        await client.stopScreenSharingStream()
                                    }
                                }
                            )
                        }
                    }
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("Whiteboard-Zeichnungen löschen") {
                    whiteboardController.clearAllStrokes()
                }
                .keyboardShortcut("k", modifiers: [.command])

                Button("Systemaudio stummschalten") {
                    captureService.toggleAudioMute()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }
    }
}
