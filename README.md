# CrossCursor

A tiny macOS menu bar app that shows crosshair lines through the mouse pointer when you double-tap **Shift**.

- Double-tap Shift (left or right) to toggle the crosshair
- Lines follow the pointer across multiple displays, Spaces and full-screen apps
- Invert mode: each line is drawn in the opposite color of whatever is beneath it, so it stays visible on any background (needs **Screen Recording** permission)
- Menu bar: invert mode / color presets / custom color, launch at login

## Requirements

- macOS 14 or later
- Xcode Command Line Tools (`swiftc`)

## Build & install

```bash
./build.sh           # builds build/CrossCursor.app
./build.sh install   # also copies it to /Applications and launches it
```

On first launch, allow **CrossCursor** in
System Settings → Privacy & Security → **Input Monitoring** (needed to detect the Shift double-tap).
The menu shows whether the shortcut is active.

Invert mode reads the screen under the lines, so it also needs **Screen Recording** permission
(System Settings → Privacy & Security → Screen & System Audio Recording). Restart the app after allowing it.

## Tuning

Constants at the top of `Sources/main.swift`:

- `Config` — double-tap timing, line width
