import Foundation
import AppKit
import ApplicationServices

/// Implements Touchback & Remote Control (`RemoteControlPanel.qml`, `TOUCHBACK_MULTITOUCH` feature flag)
/// using native macOS `CGEvent` injection and Accessibility permission verification (`AXIsProcessTrustedWithOptions`).
@MainActor
public final class RemoteControlService: ObservableObject {
    @Published public private(set) var isAccessibilityGranted: Bool = false
    @Published public var isTouchbackActive: Bool = false
    @Published public private(set) var lastInjectedEventDescription: String = "Bereit für Touchback-Eingaben vom SMART Board"

    public init() {
        checkAccessibilityPermission(prompt: false)
    }

    @discardableResult
    public func checkAccessibilityPermission(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        isAccessibilityGranted = trusted
        return trusted
    }

    /// Injects a normalized (0.0...1.0, 0.0...1.0) touch/mouse event from the SMART Board onto the active macOS display.
    public func injectNormalizedTouchEvent(normX: CGFloat, normY: CGFloat, isClick: Bool) {
        guard isTouchbackActive else { return }
        let screenFrame = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let targetPoint = CGPoint(
            x: screenFrame.minX + max(0, min(1, normX)) * screenFrame.width,
            y: screenFrame.minY + max(0, min(1, normY)) * screenFrame.height
        )

        lastInjectedEventDescription = String(
            format: "Touchback %@ @ (%.0f, %.0f)",
            isClick ? "Klick" : "Bewegung",
            targetPoint.x,
            targetPoint.y
        )

        guard isAccessibilityGranted else { return }

        let moveEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: targetPoint,
            mouseButton: .left
        )
        moveEvent?.post(tap: .cghidEventTap)

        if isClick {
            let down = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseDown,
                mouseCursorPosition: targetPoint,
                mouseButton: .left
            )
            let up = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseUp,
                mouseCursorPosition: targetPoint,
                mouseButton: .left
            )
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }
    }
}
