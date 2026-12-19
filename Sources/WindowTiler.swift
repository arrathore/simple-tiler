import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

private struct TilingWindow {
    let element: AXUIElement
    let application: AXUIElement
    let bundleIdentifier: String?
    let currentFrame: CGRect
}

private typealias AXWindowIDGetter = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

/// Owns the global event tap and applies layouts through macOS Accessibility APIs.
// The tap callback and deferred work are both serialized on the main run loop.
final class WindowTiler: @unchecked Sendable {
    private let configuration: Configuration
    private let flagMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var suppressedKeyUps: Set<CGKeyCode> = []
    private var excludedWindows: [AXUIElement] = []

    init(configuration: Configuration) { self.configuration = configuration }

    func start() throws {
        // Request macOS Accessibility trust; the same permission allows window control
        // and a modifying event tap that consumes matched shortcut presses.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            log("Grant Accessibility access to this executable in System Settings > Privacy & Security > Accessibility, then run it again.\nExecutable: \(CommandLine.arguments[0])\n")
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
        log("simple-tiler is listening for shortcuts. Press Ctrl-C to quit.")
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

        let command = match.key
        log("Shortcut detected: \(command.rawValue)\n")
        // AX calls can take much longer in some apps (Firefox in particular).
        // Return from the event-tap callback before touching another process so macOS
        // does not time out and disable the global shortcut listener.
        let targetApp = NSWorkspace.shared.frontmostApplication
        let targetProcessID = targetApp?.processIdentifier
        let targetAppName = targetApp?.localizedName ?? "the frontmost app"
        DispatchQueue.main.async { [weak self] in
            if command == .mouseLeft || command == .mouseRight {
                self?.moveMouse(command)
                return
            }
            guard let targetProcessID else {
                log("Could not determine the frontmost app.\n")
                return
            }
            self?.apply(command, processID: targetProcessID, appName: targetAppName)
        }
        return nil
    }

    /// Warp the pointer to the adjacent display, preserving its relative vertical position.
    private func moveMouse(_ command: WindowCommand) {
        guard let location = CGEvent(source: nil)?.location,
              let primary = NSScreen.screens.first else {
            log("Could not read the mouse position.\n")
            return
        }
        let primaryTop = primary.frame.maxY
        let cocoaLocation = CGPoint(x: location.x, y: primaryTop - location.y)
        guard let source = NSScreen.screens.first(where: { $0.frame.contains(cocoaLocation) }) else {
            log("Could not determine which display contains the mouse.\n")
            return
        }
        let direction: CGFloat = command == .mouseLeft ? -1 : 1
        guard let destination = adjacentScreen(to: source, direction: direction) else {
            log("No display found to the \(direction < 0 ? "left" : "right") of the mouse.\n")
            return
        }
        let relativeY = min(1, max(0, (cocoaLocation.y - source.frame.minY) / source.frame.height))
        let x = direction < 0 ? destination.frame.maxX - 5 : destination.frame.minX + 5
        let target = CGPoint(x: x, y: destination.frame.minY + relativeY * destination.frame.height)
        let quartzTarget = CGPoint(x: target.x, y: primaryTop - target.y)
        guard CGWarpMouseCursorPosition(quartzTarget) == .success else {
            log("Could not move the mouse to the neighboring display.\n")
            return
        }
        log("Moved the mouse to the display on the \(direction < 0 ? "left" : "right").\n")
    }

    private func apply(_ command: WindowCommand, processID: pid_t, appName: String) {
        let app = AXUIElementCreateApplication(processID)
        var focusedWindow: CFTypeRef?
        // Query this app directly because it is the window the user was working in before the shortcut.
        let windowResult = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focusedWindow)
        guard windowResult == .success,
              let focusedWindow else {
            log("Could not read the focused window in \(appName) (Accessibility error \(windowResult.rawValue)). Focus a standard app window and try again.\n")
            return
        }
        let window = focusedWindow as! AXUIElement

        if command == .exclude {
            if !isExcluded(window) {
                excludedWindows.append(window)
                log("Excluded the focused window from tiling. Use Ctrl-Alt-H again to include it.\n")
            } else {
                excludedWindows.removeAll { CFEqual($0, window) }
                log("Included the focused window in tiling.\n")
            }
            return
        }
        // Only a command that runs a layout makes its target a participant again.
        if command.layout != nil {
            excludedWindows.removeAll { CFEqual($0, window) }
        }

        guard let activeFrame = readFrame(of: window) else {
            log("The focused window does not expose a movable and resizable frame.\n")
            return
        }
        let position = activeFrame.origin
        let size = activeFrame.size

        // Accessibility uses a top-left origin; AppKit uses a bottom-left origin.
        // Convert the window frame to AppKit coordinates to find its current display.
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let cocoaPoint = CGPoint(x: position.x, y: primaryTop - position.y - size.height)
        let center = CGPoint(x: cocoaPoint.x + size.width / 2, y: cocoaPoint.y + size.height / 2)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else { return }
        let peerWindows = visibleResizableWindows(on: screen, excluding: window)
        if command == .vertical {
            // Vertical mode lays out the complete participating set as equal-width
            // columns. Keep an excluded focused window untouched while still tiling peers.
            var windows = peerWindows
            if !isExcluded(window), isStandardWindow(window), isWindowMovableAndResizable(window) {
                windows.insert(TilingWindow(element: window, application: app,
                                            bundleIdentifier: NSRunningApplication(processIdentifier: processID)?.bundleIdentifier,
                                            currentFrame: CGRect(x: cocoaPoint.x, y: cocoaPoint.y,
                                                                width: size.width, height: size.height)), at: 0)
            }
            let area = tilingFrame(for: screen)
            if !windows.isEmpty {
                let width = area.width / CGFloat(windows.count)
                let targets = windows.indices.map { index in
                    CGRect(x: area.minX + CGFloat(index) * width, y: area.minY,
                           width: index == windows.count - 1 ? area.maxX - (area.minX + CGFloat(index) * width) : width,
                           height: area.height)
                }.map { addingGaps(to: $0, within: area) }
                let assignment = BinarySplitTiler.minimumMovementAssignment(
                    currentFrames: windows.map(\.currentFrame), targetFrames: targets)
                let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
                var tiledCount = 0
                for (index, item) in windows.enumerated() {
                    let frame = targets[assignment[index]]
                    let position = CGPoint(x: frame.minX, y: primaryTop - frame.maxY)
                    if adjustFrame(CGRect(origin: position, size: frame.size), of: item.element,
                                   in: item.application, bundleIdentifier: item.bundleIdentifier) {
                        tiledCount += 1
                    }
                }
                for item in windows { _ = AXUIElementPerformAction(item.element, kAXRaiseAction as CFString) }
                log("Applied vertical; tiled \(tiledCount) of \(windows.count) window(s).\n")
            } else {
                log("Applied vertical; no eligible windows to tile.\n")
            }
            return
        }
        var resizeAffectsPeers = false
        var resizeOriginalFrame: CGRect?
        let target: CGRect
        if let layout = command.layout {
            // The layout fractions are applied to visibleFrame, excluding the menu bar and Dock.
            let area = tilingFrame(for: screen)
            let (x, y, width, height) = layout.rectangle
            target = CGRect(x: area.minX + area.width * x,
                            y: area.minY + area.height * y,
                            width: area.width * width,
                            height: area.height * height)
        } else if command == .center {
            let area = usableFrame(for: screen)
            target = CGRect(origin: CGPoint(x: area.midX - size.width / 2,
                                            y: area.midY - size.height / 2), size: size)
        } else if command == .almostMaximize {
            let area = usableFrame(for: screen)
            let targetSize = CGSize(width: area.width * 0.9, height: area.height * 0.9)
            target = CGRect(x: area.midX - targetSize.width / 2,
                            y: area.midY - targetSize.height / 2,
                            width: targetSize.width, height: targetSize.height)
        } else if command == .fullScreen {
            target = screen.frame
        } else if command.isResize {
            let area = tilingFrame(for: screen)
            let currentFrame = CGRect(x: cocoaPoint.x, y: cocoaPoint.y, width: size.width, height: size.height)
            resizeOriginalFrame = currentFrame
            guard let resized = resizedFrame(for: command, current: currentFrame, in: area,
                                             step: configuration.resizeStep,
                                             affectsPeers: &resizeAffectsPeers) else {
                log("Ignored \(command.rawValue); the moving edge has reached its limit.\n")
                return
            }
            if resizeAffectsPeers {
                excludedWindows.removeAll { CFEqual($0, window) }
            }
            target = resized
        } else {
            let direction: CGFloat = command == .displayLeft ? -1 : 1
            guard let destination = adjacentScreen(to: screen, direction: direction) else {
                log("No display found to the \(direction < 0 ? "left" : "right") of this window.\n")
                return
            }
            let sourceArea = usableFrame(for: screen)
            let destinationArea = usableFrame(for: destination)
            // Preserve the window's size and relative position on the destination display.
            let relativeX = (cocoaPoint.x - sourceArea.minX) / sourceArea.width
            let relativeY = (cocoaPoint.y - sourceArea.minY) / sourceArea.height
            let proposedX = destinationArea.minX + relativeX * destinationArea.width
            let proposedY = destinationArea.minY + relativeY * destinationArea.height
            // Keep the frame inside the destination where possible; oversized windows start at its edge.
            let maxX = max(destinationArea.minX, destinationArea.maxX - size.width)
            let maxY = max(destinationArea.minY, destinationArea.maxY - size.height)
            target = CGRect(x: min(max(proposedX, destinationArea.minX), maxX),
                            y: min(max(proposedY, destinationArea.minY), maxY),
                            width: size.width,
                            height: size.height)
        }
        var peerFrames: [CGRect] = []
        var operationTarget = target
        if let layout = command.layout {
            // Snapshot the other visible, resizable windows before changing any frames.
            let plan = BinarySplitTiler.plan(layout: layout,
                                             in: tilingFrame(for: screen),
                                             requestedAnchor: target,
                                             peerCount: peerWindows.count)
            let area = tilingFrame(for: screen)
            operationTarget = addingGaps(to: plan.anchor, within: area)
            let peerTargets = plan.peerFrames.map { addingGaps(to: $0, within: area) }
            let assignment = BinarySplitTiler.minimumMovementAssignment(
                currentFrames: peerWindows.map(\.currentFrame),
                targetFrames: peerTargets)
            peerFrames = assignment.map { peerTargets[$0] }
            log("Tiling plan for \(command.rawValue): \(peerWindows.count) peer window(s), anchor \(plan.anchor), peer frames \(plan.peerFrames).\n")
        } else if command.isResize && resizeAffectsPeers, let resizeOriginalFrame {
            peerFrames = resizedPeerFrames(command: command, oldAnchor: resizeOriginalFrame,
                                           newAnchor: target, peers: peerWindows.map(\.currentFrame))
        }

        let targetPosition = CGPoint(x: operationTarget.minX, y: primaryTop - operationTarget.maxY)
        let targetFrame = CGRect(origin: targetPosition, size: operationTarget.size)
        let bundleIdentifier = NSRunningApplication(processIdentifier: processID)?.bundleIdentifier
        _ = adjustFrame(targetFrame, of: window, in: app, bundleIdentifier: bundleIdentifier)

        // Apply each planned frame once using Rectangle's size-first sequence.
        var tiledPeerCount = 0
        for (peer, frame) in zip(peerWindows, peerFrames) {
            let peerPosition = CGPoint(x: frame.minX, y: primaryTop - frame.maxY)
            let peerTarget = CGRect(origin: peerPosition, size: frame.size)
            if adjustFrame(peerTarget, of: peer.element, in: peer.application,
                           bundleIdentifier: peer.bundleIdentifier) {
                tiledPeerCount += 1
            }
        }

        // AX has no public lower-window action. Raise the windows participating
        // in this screen's tiled set after geometry changes so excluded windows
        // remain behind them without changing the excluded windows' frames.
        for peer in peerWindows {
            _ = AXUIElementPerformAction(peer.element, kAXRaiseAction as CFString)
        }
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)

        if command.layout != nil || command.isResize {
            log("Applied \(command.rawValue); tiled \(tiledPeerCount) of \(peerFrames.count) peer window(s).\n")
        } else {
            log("Applied \(command.rawValue).\n")
        }
    }

    /// Apply the primary display's menu bar inset on every display. On some macOS
    /// configurations, secondary screens report a visibleFrame that reaches the
    /// top edge even though windows there must leave room for the menu bar.
    private func usableFrame(for screen: NSScreen) -> CGRect {
        let visibleFrame = screen.visibleFrame
        guard let primaryScreen = NSScreen.screens.first else { return visibleFrame }
        let menuBarHeight = max(0, primaryScreen.frame.maxY - primaryScreen.visibleFrame.maxY)
        let safeMaxY = min(visibleFrame.maxY, screen.frame.maxY - menuBarHeight)
        guard safeMaxY < visibleFrame.maxY else { return visibleFrame }
        return CGRect(x: visibleFrame.minX, y: visibleFrame.minY,
                      width: visibleFrame.width, height: max(0, safeMaxY - visibleFrame.minY))
    }

    /// Moves one frame edge by the configured step while holding its opposite edge fixed.
    private func resizedFrame(for command: WindowCommand, current frame: CGRect,
                              in area: CGRect, step: CGFloat, affectsPeers: inout Bool) -> CGRect? {
        let horizontalEpsilon: CGFloat = 1
        // The menu bar can leave the AX frame inset from the usable top edge.
        let verticalEpsilon: CGFloat = 25
        switch command {
        case .increaseHorizontally:
            let touchesLeft = frame.minX <= area.minX + horizontalEpsilon
            let touchesRight = frame.maxX >= area.maxX - horizontalEpsilon
            if touchesLeft && touchesRight { return nil }
            if touchesRight {
                affectsPeers = true
                let left = max(area.minX, frame.minX - step)
                return CGRect(x: left, y: frame.minY, width: frame.maxX - left, height: frame.height)
            }
            if touchesLeft {
                affectsPeers = true
                let right = min(area.maxX, frame.maxX + step)
                return CGRect(x: frame.minX, y: frame.minY, width: right - frame.minX, height: frame.height)
            }
            let left = max(area.minX, frame.minX - step)
            let right = min(area.maxX, frame.maxX + step)
            guard left < frame.minX || right > frame.maxX else { return nil }
            return CGRect(x: left, y: frame.minY, width: right - left, height: frame.height)
        case .decreaseHorizontally:
            let touchesLeft = frame.minX <= area.minX + horizontalEpsilon
            let touchesRight = frame.maxX >= area.maxX - horizontalEpsilon
            affectsPeers = touchesLeft || touchesRight
            if touchesLeft && !touchesRight {
                let right = max(frame.minX + 1, frame.maxX - step)
                guard right < frame.maxX else { return nil }
                return CGRect(x: frame.minX, y: frame.minY,
                              width: right - frame.minX, height: frame.height)
            }
            if touchesRight && !touchesLeft {
                let left = min(frame.maxX - 1, frame.minX + step)
                guard left > frame.minX else { return nil }
                return CGRect(x: left, y: frame.minY,
                              width: frame.maxX - left, height: frame.height)
            }
            let delta = min(step, max(0, (frame.width - 1) / 2))
            guard delta > 0 else { return nil }
            return CGRect(x: frame.minX + delta, y: frame.minY,
                          width: frame.width - 2 * delta, height: frame.height)
        case .increaseVertically:
            let touchesBottom = frame.minY <= area.minY + verticalEpsilon
            let touchesTop = frame.maxY >= area.maxY - verticalEpsilon
            if touchesBottom && touchesTop { return nil }
            if touchesTop {
                affectsPeers = true
                let bottom = max(area.minY, frame.minY - step)
                return CGRect(x: frame.minX, y: bottom, width: frame.width, height: frame.maxY - bottom)
            }
            if touchesBottom {
                affectsPeers = true
                let top = min(area.maxY, frame.maxY + step)
                return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: top - frame.minY)
            }
            let bottom = max(area.minY, frame.minY - step)
            let top = min(area.maxY, frame.maxY + step)
            guard bottom < frame.minY || top > frame.maxY else { return nil }
            return CGRect(x: frame.minX, y: bottom, width: frame.width, height: top - bottom)
        case .decreaseVertically:
            let touchesBottom = frame.minY <= area.minY + verticalEpsilon
            let touchesTop = frame.maxY >= area.maxY - verticalEpsilon
            affectsPeers = touchesBottom || touchesTop
            if touchesBottom && !touchesTop {
                let top = max(frame.minY + 1, frame.maxY - step)
                guard top < frame.maxY else { return nil }
                return CGRect(x: frame.minX, y: frame.minY,
                              width: frame.width, height: top - frame.minY)
            }
            if touchesTop && !touchesBottom {
                let bottom = min(frame.maxY - 1, frame.minY + step)
                guard bottom > frame.minY else { return nil }
                return CGRect(x: frame.minX, y: bottom,
                              width: frame.width, height: frame.maxY - bottom)
            }
            let delta = min(step, max(0, (frame.height - 1) / 2))
            guard delta > 0 else { return nil }
            return CGRect(x: frame.minX, y: frame.minY + delta,
                          width: frame.width, height: frame.height - 2 * delta)
        default:
            return nil
        }
    }

    /// Moves only peer edges that shared a boundary with the active window,
    /// preserving each peer's existing split on the perpendicular axis.
    private func resizedPeerFrames(command: WindowCommand, oldAnchor: CGRect, newAnchor: CGRect,
                                   peers: [CGRect]) -> [CGRect] {
        let epsilon: CGFloat = 30
        let gap = configuration.screenPadding
        return peers.map { peer in
            var frame = peer
            switch command {
            case .increaseHorizontally, .decreaseHorizontally:
                let sharesColumn = abs(peer.minX - oldAnchor.minX) <= epsilon
                    && abs(peer.maxX - oldAnchor.maxX) <= epsilon
                if sharesColumn {
                    // Keep vertically stacked windows in the same column aligned.
                    if abs(newAnchor.minX - oldAnchor.minX) > 0.5 {
                        frame.origin.x = newAnchor.minX
                        frame.size.width = peer.maxX - newAnchor.minX
                    }
                    if abs(newAnchor.maxX - oldAnchor.maxX) > 0.5 {
                        frame.size.width = newAnchor.maxX - frame.minX
                    }
                } else if peer.maxY > oldAnchor.minY + epsilon,
                          peer.minY < oldAnchor.maxY - epsilon,
                          abs(peer.minX - oldAnchor.maxX - gap) <= max(epsilon, gap * 0.1) {
                    let edge = newAnchor.maxX + gap
                    guard edge < peer.maxX - 1 else { return peer }
                    frame.origin.x = edge
                    frame.size.width = peer.maxX - edge
                } else if peer.maxY > oldAnchor.minY + epsilon,
                          peer.minY < oldAnchor.maxY - epsilon,
                          abs(oldAnchor.minX - peer.maxX - gap) <= max(epsilon, gap * 0.1) {
                    let edge = newAnchor.minX - gap
                    guard edge > peer.minX + 1 else { return peer }
                    frame.size.width = edge - peer.minX
                }
            case .increaseVertically, .decreaseVertically:
                let sharesRow = abs(peer.minY - oldAnchor.minY) <= epsilon
                    && abs(peer.maxY - oldAnchor.maxY) <= epsilon
                if sharesRow {
                    // Keep side-by-side windows in the same row aligned.
                    if abs(newAnchor.minY - oldAnchor.minY) > 0.5 {
                        frame.origin.y = newAnchor.minY
                        frame.size.height = peer.maxY - newAnchor.minY
                    }
                    if abs(newAnchor.maxY - oldAnchor.maxY) > 0.5 {
                        frame.size.height = newAnchor.maxY - frame.minY
                    }
                } else if peer.maxX > oldAnchor.minX + epsilon,
                          peer.minX < oldAnchor.maxX - epsilon,
                          abs(oldAnchor.minY - peer.maxY - gap) <= max(epsilon, gap * 0.1) {
                    let edge = newAnchor.minY - gap
                    guard edge > peer.minY + 1 else { return peer }
                    frame.size.height = edge - peer.minY
                } else if peer.maxX > oldAnchor.minX + epsilon,
                          peer.minX < oldAnchor.maxX - epsilon,
                          abs(peer.minY - oldAnchor.maxY - gap) <= max(epsilon, gap * 0.1) {
                    let edge = newAnchor.maxY + gap
                    guard edge < peer.maxY - 1 else { return peer }
                    frame.origin.y = edge
                    frame.size.height = peer.maxY - edge
                }
            default:
                break
            }
            return frame
        }
    }

    /// Gets regular windows visible on this display in CGWindowList stacking order,
    /// then matches each visible window to an Accessibility element for resizing.
    private func visibleResizableWindows(on screen: NSScreen, excluding activeWindow: AXUIElement) -> [TilingWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let entries = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let ownProcessID = ProcessInfo.processInfo.processIdentifier
        let activeWindowID = accessibilityWindowID(activeWindow)
        let onScreenEntries = entries.compactMap { entry -> (pid_t, CGWindowID, CGRect)? in
            guard let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let windowID = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                  layer == 0, alpha > 0.01,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
            var frame = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(bounds, &frame), !frame.isEmpty else { return nil }
            let cocoaCenter = CGPoint(x: frame.midX, y: primaryTop - frame.midY)
            guard screen.frame.contains(cocoaCenter) else { return nil }
            return (pid, windowID, frame)
        }

        var applicationWindows: [pid_t: (AXUIElement, [AXUIElement], String?)] = [:]
        var matchedWindows: [pid_t: [AXUIElement]] = [:]
        var result: [TilingWindow] = []
        for (pid, windowID, cgFrame) in onScreenEntries
            where pid != ownProcessID && windowID != activeWindowID {
            if applicationWindows[pid] == nil {
                let application = AXUIElementCreateApplication(pid)
                var rawWindows: CFTypeRef?
                guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawWindows) == .success,
                      let windows = rawWindows as? [AXUIElement] else { continue }
                let bundleIdentifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                applicationWindows[pid] = (application, windows, bundleIdentifier)
            }
            guard let (application, windows, bundleIdentifier) = applicationWindows[pid] else { continue }

            // Rectangle and other window managers use this private mapping when available.
            // Match by process and frame below if the symbol is absent or returns no ID.
            let exactWindow = windows.first { candidate in
                !isWindowAlreadyMatched(candidate, for: pid, in: matchedWindows)
                    && !CFEqual(candidate, activeWindow)
                    && accessibilityWindowID(candidate) == windowID
            }
            let window = exactWindow ?? windows
                .filter { !isWindowAlreadyMatched($0, for: pid, in: matchedWindows) && !CFEqual($0, activeWindow) }
                .compactMap { candidate -> (AXUIElement, CGRect, CGFloat)? in
                    guard isStandardWindow(candidate),
                          let frame = readFrame(of: candidate) else { return nil }
                    let distance = frameDistance(frame, from: cgFrame)
                    return (candidate, frame, distance)
                }
                .filter { $0.2 <= 24 }
                .min { $0.2 < $1.2 }?.0
            guard let window, isStandardWindow(window), isWindowMovableAndResizable(window),
                  let accessibilityFrame = readFrame(of: window), !isExcluded(window) else { continue }
            if frameDistance(accessibilityFrame, from: cgFrame) > 24,
               accessibilityWindowID(window) != windowID { continue }
            matchedWindows[pid, default: []].append(window)
            // AX uses top-left coordinates; tile frames use AppKit's bottom-left coordinates.
            let currentFrame = CGRect(x: accessibilityFrame.minX,
                                      y: primaryTop - accessibilityFrame.maxY,
                                      width: accessibilityFrame.width,
                                      height: accessibilityFrame.height)
            result.append(TilingWindow(element: window, application: application,
                                       bundleIdentifier: bundleIdentifier,
                                       currentFrame: currentFrame))
        }
        return result
    }

    private func isWindowAlreadyMatched(_ candidate: AXUIElement, for pid: pid_t,
                                        in matchedWindows: [pid_t: [AXUIElement]]) -> Bool {
        matchedWindows[pid, default: []].contains { CFEqual($0, candidate) }
    }

    private func isExcluded(_ window: AXUIElement) -> Bool {
        excludedWindows.contains { CFEqual($0, window) }
    }

    private func isStandardWindow(_ window: AXUIElement) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role) == .success
            && (role as? String) == (kAXWindowRole as String)
    }

    private func isWindowMovableAndResizable(_ window: AXUIElement) -> Bool {
        var canMove = DarwinBoolean(false)
        var canResize = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &canMove) == .success
            && canMove.boolValue
            && AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &canResize) == .success
            && canResize.boolValue
    }

    private func accessibilityWindowID(_ window: AXUIElement) -> CGWindowID? {
        guard let handle = dlopen(nil, RTLD_LAZY),
              let symbol = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        defer { dlclose(handle) }
        let getWindowID = unsafeBitCast(symbol, to: AXWindowIDGetter.self)
        var windowID: CGWindowID = 0
        guard getWindowID(window, &windowID) == .success, windowID != 0 else { return nil }
        return windowID
    }

    private func frameDistance(_ lhs: CGRect, from rhs: CGRect) -> CGFloat {
        abs(lhs.minX - rhs.minX) + abs(lhs.minY - rhs.minY)
            + abs(lhs.width - rhs.width) + abs(lhs.height - rhs.height)
    }

    /// Resize, measure the accepted frame, correct any size error, then position
    /// and verify the final frame.
    private func adjustFrame(_ target: CGRect, of window: AXUIElement, in app: AXUIElement, bundleIdentifier: String?) -> Bool {
        let enhancedUIAttribute = "AXEnhancedUserInterface" as CFString
        var enhancedValue: CFTypeRef?
        let enhancedRead = AXUIElementCopyAttributeValue(app, enhancedUIAttribute, &enhancedValue)
        let enhancedWasEnabled = enhancedRead == .success && (enhancedValue as? Bool) == true
        let assistiveTechnologyIsEnabled = NSWorkspace.shared.isVoiceOverEnabled
            || NSWorkspace.shared.isSwitchControlEnabled
        let shouldRestoreEnhancedUI = assistiveTechnologyIsEnabled
            || !Self.isKnownChromiumBrowser(bundleIdentifier)

        var disabledEnhancedUI = false
        if enhancedWasEnabled {
            disabledEnhancedUI = AXUIElementSetAttributeValue(app, enhancedUIAttribute, kCFBooleanFalse) == .success
            if disabledEnhancedUI {
                log("Temporarily disabled AXEnhancedUserInterface for the window adjustment.\n")
            }
        }
        defer {
            // Rectangle's automatic policy leaves this off for Chromium apps unless
            // VoiceOver or Switch Control is active; other apps get their prior state back.
            if enhancedWasEnabled && disabledEnhancedUI && shouldRestoreEnhancedUI {
                _ = AXUIElementSetAttributeValue(app, enhancedUIAttribute, kCFBooleanTrue)
            }
        }

        guard var actual = readFrame(of: window) else { return false }
        let initialServerFrame = accessibilityWindowID(window).flatMap(windowServerFrame)
        // AX and WindowServer can report different extents for the same window
        // (for example, when the title bar is outside the AX content bounds).
        // Preserve that measured inset so the WindowServer frame fills the tile.
        let accessibilityTarget: CGRect
        if let initialServerFrame {
            accessibilityTarget = CGRect(
                x: target.minX - (initialServerFrame.minX - actual.minX),
                y: target.minY - (initialServerFrame.minY - actual.minY),
                width: target.width - (initialServerFrame.width - actual.width),
                height: target.height - (initialServerFrame.height - actual.height))
        } else {
            accessibilityTarget = target
        }

        if !approximatelyEqual(actual.size, accessibilityTarget.size) {
            guard setSize(accessibilityTarget.size, of: window) == .success,
                  let resized = readFrame(of: window) else {
                log("Window resize failed.\n")
                return false
            }
            actual = resized

            // Correct from the measured error. Accessibility accepts an absolute
            // size, so applying this delta requests the target size.
            if !approximatelyEqual(actual.size, accessibilityTarget.size) {
                let widthError = accessibilityTarget.width - actual.size.width
                let heightError = accessibilityTarget.height - actual.size.height
                let correction = CGSize(width: actual.size.width + widthError,
                                        height: actual.size.height + heightError)
                guard setSize(correction, of: window) == .success,
                      let corrected = readFrame(of: window) else {
                    log("Window size correction failed.\n")
                    return false
                }
                actual = corrected
            }
        }

        if !approximatelyEqual(actual.origin, accessibilityTarget.origin) {
            guard setPosition(accessibilityTarget.origin, of: window) == .success else {
                log("Window move failed.\n")
                return false
            }
        }
        guard let finalFrame = readFrame(of: window) else { return false }
        if !approximatelyEqual(finalFrame, accessibilityTarget) {
            // A size correction can shift the origin, so put it back and verify
            // the complete frame after all geometry changes.
            if !approximatelyEqual(finalFrame.size, accessibilityTarget.size),
               setSize(accessibilityTarget.size, of: window) != .success {
                log("Window final size correction failed.\n")
                return false
            }
            if !approximatelyEqual(finalFrame.origin, accessibilityTarget.origin),
               setPosition(accessibilityTarget.origin, of: window) != .success {
                log("Window final reposition failed.\n")
                return false
            }
            guard let verifiedFrame = readFrame(of: window), approximatelyEqual(verifiedFrame, accessibilityTarget) else {
                log("The app accepted a different frame than requested.\n")
                return false
            }
        }
        if initialServerFrame != nil {
            guard let finalServerFrame = accessibilityWindowID(window).flatMap(windowServerFrame) else {
                log("Could not verify the final WindowServer frame.\n")
                return false
            }
            guard approximatelyEqual(finalServerFrame, target) else {
                log("WindowServer frame differs from tile: actual \(finalServerFrame.debugDescription), requested \(target.debugDescription).\n")
                return false
            }
        }
        return true
    }

    private func windowServerFrame(of windowID: CGWindowID) -> CGRect? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let entries = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]],
              let entry = entries.first(where: {
                  ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID
              }),
              let bounds = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
        var frame = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(bounds, &frame), !frame.isEmpty else { return nil }
        return frame
    }

    private func readFrame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    private func setPosition(_ position: CGPoint, of window: AXUIElement) -> AXError {
        var position = position
        guard let value = AXValueCreate(.cgPoint, &position) else { return .failure }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    private func setSize(_ size: CGSize, of window: AXUIElement) -> AXError {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return .failure }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }

    private func approximatelyEqual(_ lhs: CGPoint, _ rhs: CGPoint) -> Bool {
        abs(lhs.x - rhs.x) <= 1 && abs(lhs.y - rhs.y) <= 1
    }

    private func approximatelyEqual(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
    }

    private func approximatelyEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        approximatelyEqual(lhs.origin, rhs.origin) && approximatelyEqual(lhs.size, rhs.size)
    }

    private static func isKnownChromiumBrowser(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        let browserFamilies = [
            "com.google.Chrome", "org.chromium.Chromium", "com.microsoft.edgemac",
            "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
            "com.operasoftware.OperaNext", "com.operasoftware.OperaDeveloper",
            "com.operasoftware.OperaNightly", "com.operasoftware.OperaGX",
            "com.operasoftware.OperaGXNext", "com.operasoftware.OperaGXDeveloper",
            "com.operasoftware.OperaGXNightly",
            "company.thebrowser.Browser", "company.thebrowser.dia", "ai.perplexity.comet",
            "com.openai.atlas"
        ]
        return browserFamilies.contains {
            bundleIdentifier == $0 || bundleIdentifier.hasPrefix("\($0).")
        }
    }

    /// Select the closest horizontally placed display, preferring one that overlaps vertically.
    private func adjacentScreen(to source: NSScreen, direction: CGFloat) -> NSScreen? {
        let candidates = NSScreen.screens.filter { candidate in
            direction < 0 ? candidate.frame.midX < source.frame.midX : candidate.frame.midX > source.frame.midX
        }
        let overlapping = candidates.filter { candidate in
            min(source.frame.maxY, candidate.frame.maxY) > max(source.frame.minY, candidate.frame.minY)
        }
        let pool = overlapping.isEmpty ? candidates : overlapping
        return pool.min { first, second in
            let firstDistance = abs(first.frame.midX - source.frame.midX)
            let secondDistance = abs(second.frame.midX - source.frame.midX)
            if firstDistance != secondDistance { return firstDistance < secondDistance }
            return abs(first.frame.midY - source.frame.midY) < abs(second.frame.midY - source.frame.midY)
        }
    }

    /// Apply the configured edge margin to the area used by tiling layouts.
    private func tilingFrame(for screen: NSScreen) -> CGRect {
        let area = usableFrame(for: screen)
        let horizontalPadding = min(configuration.screenPadding, area.width / 2)
        let verticalPadding = min(configuration.screenPadding, area.height / 2)
        return area.insetBy(dx: horizontalPadding, dy: verticalPadding)
    }

    /// Shrink cells on shared sides by half the gap, leaving outer padding to
    /// the already-inset tiling area.
    private func addingGaps(to frame: CGRect, within area: CGRect) -> CGRect {
        let halfGap = configuration.screenPadding / 2
        guard halfGap > 0 else { return frame }
        let epsilon: CGFloat = 0.01
        let left = abs(frame.minX - area.minX) > epsilon ? halfGap : 0
        let right = abs(frame.maxX - area.maxX) > epsilon ? halfGap : 0
        let bottom = abs(frame.minY - area.minY) > epsilon ? halfGap : 0
        let top = abs(frame.maxY - area.maxY) > epsilon ? halfGap : 0
        return CGRect(x: frame.minX + left, y: frame.minY + bottom,
                      width: max(0, frame.width - left - right),
                      height: max(0, frame.height - bottom - top))
    }
}

/// C callback used by the Core Graphics event tap. `start()` keeps this tiler alive
/// while the run loop is active, so the unretained pointer in userInfo remains valid.
private func eventCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tiler = Unmanaged<WindowTiler>.fromOpaque(userInfo).takeUnretainedValue()
    return tiler.handle(event)
}
