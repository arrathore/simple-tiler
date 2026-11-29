import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Owns the global event tap and applies layouts through macOS Accessibility APIs.
final class WindowTiler {
    private let configuration: Configuration
    private let flagMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var suppressedKeyUps: Set<CGKeyCode> = []

    init(configuration: Configuration) { self.configuration = configuration }

    func start() throws {
        // Request macOS Accessibility trust; the same permission allows window control
        // and a modifying event tap that consumes matched shortcut presses.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            fputs("Grant Accessibility access to this executable in System Settings > Privacy & Security > Accessibility, then run it again.\nExecutable: \(CommandLine.arguments[0])\n", stderr)
            throw NSError(domain: "simple-tiler", code: 1)
        }
        // Listen for both halves of a matched keystroke so the target app sees neither one.
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        // Keep both the tap and its run-loop source alive while listening in this process.
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: eventCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            throw NSError(domain: "simple-tiler", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create the global shortcut listener. Check Accessibility access in System Settings > Privacy & Security > Accessibility."])
        }
        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        print("simple-tiler is listening for shortcuts. Press Ctrl-C to quit.")
        CFRunLoopRun()
    }

    func handle(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        // macOS disables taps that run too long or after certain input events; turn it back on.
        if event.type == .tapDisabledByTimeout || event.type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        // Ignore unrelated keys and combinations, allowing normal input to reach the frontmost app.
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        if event.type == .keyUp, suppressedKeyUps.remove(code) != nil {
            return nil
        }
        guard event.type == .keyDown else { return Unmanaged.passUnretained(event) }
        let flags = event.flags.intersection(flagMask)
        guard let match = configuration.shortcuts.first(where: { $0.value.keyCode == code && $0.value.modifiers == flags }) else {
            return Unmanaged.passUnretained(event)
        }
        suppressedKeyUps.insert(code)
        fputs("Shortcut detected: \(match.key.rawValue)\n", stderr)
        placeFocusedWindow(match.key)
        return nil
    }

    private func placeFocusedWindow(_ layout: Layout) {
        guard let frontmostApp = NSWorkspace.shared.frontmostApplication else {
            fputs("Could not determine the frontmost app.\n", stderr)
            return
        }
        let app = AXUIElementCreateApplication(frontmostApp.processIdentifier)
        var focusedWindow: CFTypeRef?
        // Query this app directly because it is the window the user was working in before the shortcut.
        let windowResult = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focusedWindow)
        guard windowResult == .success,
              let focusedWindow else {
            fputs("Could not read the focused window in \(frontmostApp.localizedName ?? "the frontmost app") (Accessibility error \(windowResult.rawValue)). Focus a standard app window and try again.\n", stderr)
            return
        }
        let window = focusedWindow as! AXUIElement

        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue else {
            fputs("The focused window does not expose a movable and resizable frame.\n", stderr)
            return
        }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return }

        // Accessibility uses a top-left origin; AppKit uses a bottom-left origin.
        // Convert the window frame to AppKit coordinates to find its current display.
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let cocoaPoint = CGPoint(x: position.x, y: primaryTop - position.y - size.height)
        let center = CGPoint(x: cocoaPoint.x + size.width / 2, y: cocoaPoint.y + size.height / 2)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        
        // The layout fractions are applied to visibleFrame, excluding the menu bar and Dock.
        let (x, y, width, height) = layout.rectangle
        let target = CGRect(x: area.minX + area.width * x,
                            y: area.minY + area.height * y,
                            width: area.width * width,
                            height: area.height * height)
        var axPosition = CGPoint(x: target.minX, y: primaryTop - target.maxY)
        var axSize = CGSize(width: target.width, height: target.height)
        guard let newPosition = AXValueCreate(.cgPoint, &axPosition), let newSize = AXValueCreate(.cgSize, &axSize) else { return }
        
        // Move first, then resize; some apps reset the size when a window is repositioned.
        let positionResult = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, newPosition)
        let sizeResult = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, newSize)
        guard sizeResult == .success && positionResult == .success else {
            fputs("Window move/resize failed (size: \(sizeResult.rawValue), position: \(positionResult.rawValue)). Check Accessibility access and try a different app window.\n", stderr)
            return
        }
        fputs("Moved window to \(layout.rawValue).\n", stderr)
    }
}

/// C callback used by the Core Graphics event tap. `start()` keeps this tiler alive
/// while the run loop is active, so the unretained pointer in userInfo remains valid.
private func eventCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tiler = Unmanaged<WindowTiler>.fromOpaque(userInfo).takeUnretainedValue()
    return tiler.handle(event)
}
