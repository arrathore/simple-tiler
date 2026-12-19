import CoreGraphics

/// A destination region, represented by its name in the config file.
enum Layout: String, CaseIterable {
    case left, right, topLeft = "top-left", topRight = "top-right"
    case bottomLeft = "bottom-left", bottomRight = "bottom-right"

    /// Returns x, y, width, and height as fractions of the usable screen area.
    /// AppKit's screen coordinates start at the bottom-left, so the top regions use y = 0.5.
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

/// A configured command. Display moves are commands without a screen-region layout.
enum WindowCommand: String, CaseIterable {
    case left, right, topLeft = "top-left", topRight = "top-right"
    case bottomLeft = "bottom-left", bottomRight = "bottom-right"
    case vertical
    case displayLeft = "display-left", displayRight = "display-right"
    case mouseLeft = "mouse-left", mouseRight = "mouse-right"
    case center, almostMaximize = "almost-maximize", fullScreen = "full-screen"
    case exclude
    case increaseHorizontally = "increase-horizontally", decreaseHorizontally = "decrease-horizontally"
    case increaseVertically = "increase-vertically", decreaseVertically = "decrease-vertically"

    var layout: Layout? { Layout(rawValue: rawValue) }

    var isResize: Bool {
        switch self {
        case .increaseHorizontally, .decreaseHorizontally,
             .increaseVertically, .decreaseVertically: return true
        default: return false
        }
    }
}
