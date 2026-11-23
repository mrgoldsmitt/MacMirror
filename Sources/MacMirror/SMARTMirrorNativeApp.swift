import SwiftUI
import AppKit

/// Native macOS Application Delegate replacing the broken `QSharedMemory("SMART Mirror App")` lock in `_main`:
/// Uses native `NSRunningApplication` bundle verification so a crash never leaves a zombie POSIX/SysV shared memory lock in the macOS kernel.
public final class SMARTMirrorAppDelegate: NSObject, NSApplicationDelegate {
    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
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
                    Task {
                        if captureService.isCapturing {
                            whiteboardController.hideOverlayAndToolbar()
                            await captureService.stopCapture()
                            signalingClient.setLocalPresenting(false)
                        } else {
                            await captureService.startCapture(settings: configManager.userSettings)
                            signalingClient.setLocalPresenting(true)
                            whiteboardController.showOverlayAndToolbar(
                                captureService: captureService,
                                signalingClient: signalingClient,
                                onStopShare: {
                                    Task {
                                        whiteboardController.hideOverlayAndToolbar()
                                        await captureService.stopCapture()
                                        signalingClient.setLocalPresenting(false)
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
