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

The default config is `~/Library/Application Support/simple-tiler/config.toml`. Use `simple-tiler init` to create it. Pass `--config PATH` to use a different file.

```toml
[settings]
resize-step = 50

[shortcuts]
left = "ctrl+alt+cmd+left"
right = "ctrl+alt+cmd+right"
top-left = "ctrl+alt+cmd+1"
top-right = "ctrl+alt+cmd+2"
bottom-left = "ctrl+alt+cmd+3"
bottom-right = "ctrl+alt+cmd+4"
display-left = "ctrl+alt+cmd+shift+left"
display-right = "ctrl+alt+cmd+shift+right"
center = "ctrl+alt+cmd+5"
almost-maximize = "ctrl+alt+cmd+6"
increase-horizontally = "ctrl+alt+cmd+shift+comma"
decrease-horizontally = "ctrl+alt+cmd+shift+period"
increase-vertically = "ctrl+alt+cmd+shift+right-bracket"
decrease-vertically = "ctrl+alt+cmd+shift+left-bracket"
```

`resize-step` sets the number of pixels each resize command adds or removes; it defaults to `50` when omitted. Available modifiers are `cmd`, `ctrl`, `alt`, and `shift`. Keys include letters, digits, punctuation, arrows, navigation keys, `f1` through `f20`, and numeric keypad keys. Use names such as `equal`, `minus`, `left-bracket`, and `keypad-1` when a punctuation symbol conflicts with the `+` separator. Run `simple-tiler validate` to check the file and duplicate bindings.

## Behavior

The focused window reserves the selected half or corner quarter of its display. Other visible, resizable windows on the active Space and display divide the remaining area using binary splits. If one other window remains after a quarter is selected, the focused window expands to its same-side half. Resize shortcuts increase or decrease the focused window horizontally or vertically by `resize-step`. Increasing expands from the side at the usable display boundary; when neither side touches a boundary, the window expands equally on both sides and other windows stay in place. Boundary-driven resizing reflows the other visible windows around the new frame. Display shortcuts move the focused window to the nearest display on that side while preserving its size and relative position. Center moves the focused window to the center of its display without resizing it; almost-maximize centers it at 90% of the usable display area. These commands leave other windows alone. The menu bar and Dock are excluded.

`run` stays in the foreground until interrupted with Ctrl-C and prints when it is listening. Press a configured shortcut while a regular app window is focused to move and resize it. macOS Accessibility access is required.
