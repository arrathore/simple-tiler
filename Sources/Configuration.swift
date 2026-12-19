import CoreGraphics
import Foundation

/// A parsed global shortcut in the same form used by macOS keyboard events.
struct Shortcut: Equatable {
    let keyCode: CGKeyCode
    let modifiers: CGEventFlags

    init(_ source: String) throws {
        // The final token names the key; all preceding tokens must be modifiers.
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
        // These are macOS virtual keycodes, which identify physical keys rather than typed characters.
        // Named punctuation aliases make keys such as '+' possible despite '+' separating tokens.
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

/// Errors presented when a shortcut file is malformed or incomplete.
enum ConfigError: Error, CustomStringConvertible {
    case invalidShortcut(String)
    case invalidLine(Int)
    case missingShortcut(String)
    case duplicateShortcut(String, String)
    case invalidResizeStep
    case invalidScreenPadding

    var description: String {
        switch self {
        case .invalidShortcut(let value): return "Invalid shortcut '\(value)'"
        case .invalidLine(let line): return "Invalid config syntax on line \(line)"
        case .missingShortcut(let name): return "Missing shortcut for \(name)"
        case .duplicateShortcut(let first, let second): return "\(second) duplicates the shortcut for \(first)"
        case .invalidResizeStep: return "resize-step must be a positive whole number of pixels"
        case .invalidScreenPadding: return "screen-padding must be a non-negative number of points"
        }
    }
}

/// Configured shortcut bindings and the window resize increment.
struct Configuration {
    let shortcuts: [WindowCommand: Shortcut]
    let resizeStep: CGFloat
    let screenPadding: CGFloat
    private static let defaultResizeStep: CGFloat = 50
    private static let defaultScreenPadding: CGFloat = 0

    // New commands have defaults so config files created by older versions still load.
    private static let addedCommandDefaults: [WindowCommand: String] = [
        .displayLeft: "ctrl+alt+cmd+shift+left",
        .displayRight: "ctrl+alt+cmd+shift+right",
        .mouseLeft: "ctrl+alt+shift+left",
        .mouseRight: "ctrl+alt+shift+right",
        .center: "ctrl+alt+cmd+5",
        .almostMaximize: "ctrl+alt+cmd+6",
        .fullScreen: "ctrl+alt+enter",
        .increaseHorizontally: "ctrl+alt+cmd+shift+comma",
        .decreaseHorizontally: "ctrl+alt+cmd+shift+period",
        .increaseVertically: "ctrl+alt+cmd+shift+right-bracket",
        .decreaseVertically: "ctrl+alt+cmd+shift+left-bracket",
        .vertical: "ctrl+alt+v",
        .exclude: "ctrl+alt+h"
    ]

    /// Written by the `init` command when creating a new config file.
    static let sample = """
    [settings]
    resize-step = 50
    screen-padding = 0

    [shortcuts]
    left = "ctrl+alt+left"
    right = "ctrl+alt+right"

    top-left = "ctrl+alt+u"
    top-right = "ctrl+alt+i"
    bottom-left = "ctrl+alt+j"
    bottom-right = "ctrl+alt+k"
    vertical = "ctrl+alt+v"

    display-left = "ctrl+alt+cmd+left"
    display-right = "ctrl+alt+cmd+right"
    mouse-left = "ctrl+alt+shift+left"
    mouse-right = "ctrl+alt+shift+right"

    center = "ctrl+alt+c"
    almost-maximize = "ctrl+alt+/"
    full-screen = "ctrl+alt+enter"fg

    increase-horizontally = "ctrl+alt+up"
    decrease-horizontally = "ctrl+alt+down"
    increase-vertically = "ctrl+alt+shift+up"
    decrease-vertically = "ctrl+alt+shift+down"
    exclude = "ctrl+alt+h"
    """

    init(contents: String) throws {
        var values: [String: String] = [:]
        var table: String?
        var resizeStep = Self.defaultResizeStep
        var screenPadding = Self.defaultScreenPadding
        for (index, rawLine) in contents.components(separatedBy: .newlines).enumerated() {
            // This intentionally supports the small TOML subset used by settings and shortcuts.
            let line = rawLine.split(separator: "#", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if line.isEmpty { continue }
            if line.first == "[", line.last == "]" {
                let name = String(line.dropFirst().dropLast())
                guard name == "shortcuts" || name == "settings" else { throw ConfigError.invalidLine(index + 1) }
                table = name
                continue
            }
            guard let table, let equals = line.firstIndex(of: "=") else { throw ConfigError.invalidLine(index + 1) }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            let rawValue = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if table == "settings" {
                if name == "resize-step" {
                    guard let parsedStep = Double(rawValue), parsedStep > 0,
                          parsedStep.isFinite, parsedStep.rounded() == parsedStep else { throw ConfigError.invalidResizeStep }
                    resizeStep = CGFloat(parsedStep)
                } else if name == "screen-padding" {
                    guard let parsedPadding = Double(rawValue), parsedPadding >= 0,
                          parsedPadding.isFinite else { throw ConfigError.invalidScreenPadding }
                    screenPadding = CGFloat(parsedPadding)
                } else {
                    throw ConfigError.invalidLine(index + 1)
                }
            } else {
                guard rawValue.count >= 2, rawValue.first == "\"", rawValue.last == "\"" else { throw ConfigError.invalidLine(index + 1) }
                values[name] = String(rawValue.dropFirst().dropLast())
            }
        }
        var parsed: [WindowCommand: Shortcut] = [:]
        // Require every action so a missing binding cannot silently disable a layout.
        for command in WindowCommand.allCases {
            guard let value = values[command.rawValue] ?? Self.addedCommandDefaults[command] else {
                throw ConfigError.missingShortcut(command.rawValue)
            }
            parsed[command] = try Shortcut(value)
        }
        // A single key chord cannot distinguish two commands, so reject duplicates up front.
        for a in WindowCommand.allCases {
            for b in WindowCommand.allCases where a.rawValue < b.rawValue {
                if parsed[a] == parsed[b] { throw ConfigError.duplicateShortcut(a.rawValue, b.rawValue) }
            }
        }
        shortcuts = parsed
        self.resizeStep = resizeStep
        self.screenPadding = screenPadding
    }
}
