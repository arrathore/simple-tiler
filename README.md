# Simple Window Tiler

Simple Tiler is a macOS command-line window tiler. It listens for configurable global shortcuts, places the focused window in a screen region, and tiles other visible windows around it.

## Build and run

Requires macOS 13 or newer and Swift 6. Build and initialize the default config with:

```sh
swift build -c release
swift run simple-tiler init
swift run simple-tiler validate
swift run simple-tiler run
```

The executable is created at `.build/release/simple-tiler`. `run` requests Accessibility access, which is needed to listen for and consume global shortcuts and to move or resize windows. Approve it in the macOS prompt, then run the command again. If no prompt appears, add the printed executable path in **System Settings > Privacy & Security > Accessibility**. If it does not appear in the list, click **+**, press **Cmd-Shift-G**, and enter the path.

## Configuration

The default config is `~/Library/Application Support/simple-tiler/config.toml`. Use `simple-tiler init` to create it. Pass `--config PATH` to use a different file. Runtime logging is enabled by default; pass `--no-logging` to silence it.

```toml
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
full-screen = "ctrl+alt+enter"

increase-horizontally = "ctrl+alt+up"
decrease-horizontally = "ctrl+alt+down"
increase-vertically = "ctrl+alt+shift+up"
decrease-vertically = "ctrl+alt+shift+down"
exclude = "ctrl+alt+h"
```

`resize-step` sets the number of pixels each resize command adds or removes; it defaults to `50` when omitted. `screen-padding` sets the inset in points between tiled windows and the usable display edges, and the gap between adjacent tiled windows; it defaults to `0` and accepts fractional values. It applies to region layouts and vertical mode. Available modifiers are `cmd`, `ctrl`, `alt`, and `shift`. Keys include letters, digits, punctuation, arrows, navigation keys, `f1` through `f20`, and numeric keypad keys. Use names such as `equal`, `minus`, `left-bracket`, and `keypad-1` when a punctuation symbol conflicts with the `+` separator. Run `simple-tiler validate` to check the file and duplicate bindings.

## Behavior

The focused window reserves the selected half or corner quarter of its display. Other visible, resizable windows on the active Space and display divide the remaining area using binary splits. If one other window remains after a quarter is selected, the focused window expands to its same-side half. Vertical mode (`ctrl+alt+v` by default) tiles all eligible visible windows on the focused window's display as equal-width columns spanning the usable height. Resize shortcuts increase or decrease the focused window horizontally or vertically by `resize-step`. Increasing expands from the side at the usable display boundary; when neither side touches a boundary, the window expands equally on both sides and other windows stay in place. Boundary-driven resizing reflows the other visible windows around the new frame. Display shortcuts move the focused window to the nearest display on that side while preserving its size and relative position. Mouse shortcuts (Ctrl-Alt-Shift-Left and Ctrl-Alt-Shift-Right by default) move the pointer to the adjacent display at the same relative vertical position. Center moves the focused window to the center of its display without resizing it; almost-maximize centers it at 90% of the usable display area; full-screen fills the display bounds, including the menu bar and Dock. These commands leave other windows alone. Press `exclude` (Ctrl-Alt-H by default) to toggle the focused window out of tiling; excluded windows keep their current position and size while other windows are tiled. Running any other window command on an excluded window includes it again and runs that command. Vertical mode preserves excluded windows in place. The menu bar and Dock are excluded from tiled layouts.

`run` stays in the foreground until interrupted with Ctrl-C and prints when it is listening. Press a configured shortcut while a regular app window is focused to move and resize it. macOS Accessibility access is required.
