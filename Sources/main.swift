import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

enum Layout: String, CaseIterable {
    case left, right, topLeft = "top-left", topRight = "top-right"
    case bottomLeft = "bottom-left", bottomRight = "bottom-right"

    var rectangle: (CGFloat, CGFloat, CGFloat, CGFloat) {
        switch self {
        case .left: return (0, 0, 0.5, 1)
        case .right: return (0.5, 0, 0.5, 1)
        case .topLeft: return (0, 0.5, 0.5, 0.5)
        case .topRight: return (0.5, 0.5, 0.5, 0.5)
        case .bottomLeft: return (0, 0, 0.5, 0.5)
        case .bottomRight: return (0.5, 0, 0.5, 0.5)
        }
    }
}

struct Shortcut: Equatable {
    let keyCode: CGKeyCode
    let modifiers: CGEventFlags

    init(_ source: String) throws {
        let parts = source.lowercased().split(separator: "+").map(String.init)
        guard let key = parts.last, !key.isEmpty else { throw ConfigError.invalidShortcut(source) }
        var flags: CGEventFlags = []
        for modifier in parts.dropLast() {
            switch modifier {
            case "cmd", "command": flags.insert(.maskCommand)
            case "ctrl", "control": flags.insert(.maskControl)
            case "alt", "option": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            default: throw ConfigError.invalidShortcut(source)
            }
        }
        let keys: [String: CGKeyCode] = [
            // ANSI letters and digits (keycodes are physical and independent of Shift).
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
            "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26,
            "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38,
            "k": 40, "n": 45, "m": 46,

            // Punctuation keys, available by name where a symbol conflicts with '+' syntax.
            "equal": 24, "=": 24, "minus": 27, "-": 27,
            "right-bracket": 30, "]": 30, "left-bracket": 33, "[": 33,
            "quote": 39, "'": 39, "semicolon": 41, ";": 41, "backslash": 42, "\\": 42,
            "comma": 43, ",": 43, "slash": 44, "/": 44, "period": 47, ".": 47,
            "grave": 50, "`": 50,

            // Editing, navigation, arrows, function, and keypad keys.
            "return": 36, "enter": 36, "tab": 48, "space": 49, "escape": 53,
            "backspace": 51, "delete": 51, "forward-delete": 117,
            "home": 115, "end": 119, "page-up": 116, "page-down": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
            "help": 114, "menu": 110,
            "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
            "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
            "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79,
            "f19": 80, "f20": 90,
            "keypad-0": 82, "keypad-1": 83, "keypad-2": 84, "keypad-3": 85,
            "keypad-4": 86, "keypad-5": 87, "keypad-6": 88, "keypad-7": 89,
            "keypad-8": 91, "keypad-9": 92, "keypad-decimal": 65, "keypad-multiply": 67,
            "keypad-plus": 69, "keypad-clear": 71, "keypad-divide": 75, "keypad-enter": 76,
            "keypad-minus": 78, "keypad-equal": 81,
            "section": 10, "yen": 93, "underscore": 94, "keypad-comma": 95,
            "eisu": 102, "kana": 104
        ]
        guard let code = keys[key] else { throw ConfigError.invalidShortcut(source) }
        keyCode = code
        modifiers = flags
    }
}

enum ConfigError: Error, CustomStringConvertible {
    case invalidShortcut(String)
    case invalidLine(Int)
    case missingShortcut(String)
    case duplicateShortcut(String, String)

    var description: String {
        switch self {
        case .invalidShortcut(let value): return "Invalid shortcut '\(value)'"
        case .invalidLine(let line): return "Invalid config syntax on line \(line)"
        case .missingShortcut(let name): return "Missing shortcut for \(name)"
        case .duplicateShortcut(let first, let second): return "\(second) duplicates the shortcut for \(first)"
        }
    }
}

struct Configuration {
    let shortcuts: [Layout: Shortcut]

    static let sample = """
    [shortcuts]
    left = "ctrl+alt+cmd+left"
    right = "ctrl+alt+cmd+right"
    top-left = "ctrl+alt+cmd+1"
    top-right = "ctrl+alt+cmd+2"
    bottom-left = "ctrl+alt+cmd+3"
    bottom-right = "ctrl+alt+cmd+4"
    """

    init(contents: String) throws {
        var values: [String: String] = [:]
        var inShortcuts = false
        for (index, rawLine) in contents.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.split(separator: "#", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if line.isEmpty { continue }
            if line == "[shortcuts]" { inShortcuts = true; continue }
            guard inShortcuts, let equals = line.firstIndex(of: "=") else { throw ConfigError.invalidLine(index + 1) }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            let rawValue = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard rawValue.count >= 2, rawValue.first == "\"", rawValue.last == "\"" else { throw ConfigError.invalidLine(index + 1) }
            values[name] = String(rawValue.dropFirst().dropLast())
        }
        var parsed: [Layout: Shortcut] = [:]
        for layout in Layout.allCases {
            guard let value = values[layout.rawValue] else { throw ConfigError.missingShortcut(layout.rawValue) }
            parsed[layout] = try Shortcut(value)
        }
        for a in Layout.allCases {
            for b in Layout.allCases where a.rawValue < b.rawValue {
                if parsed[a] == parsed[b] { throw ConfigError.duplicateShortcut(a.rawValue, b.rawValue) }
            }
        }
        shortcuts = parsed
    }
}

let defaultConfigURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/simple-tiler/config.toml")

func configURL(from arguments: [String]) throws -> URL {
    if let index = arguments.firstIndex(of: "--config") {
        guard arguments.indices.contains(index + 1) else { throw ConfigError.invalidLine(0) }
        return URL(fileURLWithPath: (arguments[index + 1] as NSString).expandingTildeInPath)
    }
    return defaultConfigURL
}

final class WindowTiler {
    private let configuration: Configuration
    private let flagMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    init(configuration: Configuration) { self.configuration = configuration }

    func start() throws {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            fputs("Grant Accessibility access to this executable in System Settings > Privacy & Security > Accessibility, then run it again.\nExecutable: \(CommandLine.arguments[0])\n", stderr)
            throw NSError(domain: "simple-tiler", code: 1)
        }
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: eventCallback, userInfo: nil) else {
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
        if event.type == .tapDisabledByTimeout || event.type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection(flagMask)
        guard let match = configuration.shortcuts.first(where: { $0.value.keyCode == code && $0.value.modifiers == flags }) else {
            return Unmanaged.passUnretained(event)
        }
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

        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let cocoaPoint = CGPoint(x: position.x, y: primaryTop - position.y - size.height)
        let center = CGPoint(x: cocoaPoint.x + size.width / 2, y: cocoaPoint.y + size.height / 2)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let (x, y, width, height) = layout.rectangle
        let target = CGRect(x: area.minX + area.width * x,
                            y: area.minY + area.height * y,
                            width: area.width * width,
                            height: area.height * height)
        var axPosition = CGPoint(x: target.minX, y: primaryTop - target.maxY)
        var axSize = CGSize(width: target.width, height: target.height)
        guard let newPosition = AXValueCreate(.cgPoint, &axPosition), let newSize = AXValueCreate(.cgSize, &axSize) else { return }
        let sizeResult = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, newSize)
        let positionResult = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, newPosition)
        guard sizeResult == .success && positionResult == .success else {
            fputs("Window move/resize failed (size: \(sizeResult.rawValue), position: \(positionResult.rawValue)). Check Accessibility access and try a different app window.\n", stderr)
            return
        }
        fputs("Moved window to \(layout.rawValue).\n", stderr)
    }
}

nonisolated(unsafe) private var runningTiler: WindowTiler?

private func eventCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    runningTiler?.handle(event) ?? Unmanaged.passUnretained(event)
}

func main() {
    do {
        let args = Array(CommandLine.arguments.dropFirst())
        let command = args.first ?? "run"
        let url = try configURL(from: args)
        switch command {
        case "init":
            let manager = FileManager.default
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if manager.fileExists(atPath: url.path) { throw NSError(domain: "simple-tiler", code: 3, userInfo: [NSLocalizedDescriptionKey: "Config already exists at \(url.path)"]) }
            try Configuration.sample.write(to: url, atomically: true, encoding: .utf8)
            print("Created \(url.path)")
        case "validate":
            let config = try Configuration(contents: String(contentsOf: url, encoding: .utf8))
            _ = config
            print("Config is valid: \(url.path)")
        case "run":
            let config = try Configuration(contents: String(contentsOf: url, encoding: .utf8))
            let tiler = WindowTiler(configuration: config)
            runningTiler = tiler
            try tiler.start()
        default:
            fputs("Usage: simple-tiler [init|validate|run] [--config PATH]\n", stderr)
            exit(2)
        }
    } catch {
        fputs("simple-tiler: \(error)\n", stderr)
        exit(1)
    }
}

main()
