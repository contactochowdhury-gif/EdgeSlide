# EdgeSlide

A free, native, zero-dependency, local-only macOS menu bar app (Swift 5.9+, macOS 12+) for trackpad edge gestures.

## Features
- **Right edge:** Slide up/down for volume (CoreAudio)
- **Left edge:** Slide up/down for display brightness (follows the screen under cursor)
- **Top edge:** Switch Apps, Scrub Video, Keyboard Brightness, Media, or Off
- **Bottom edge:** Keyboard Brightness (auto-switches to Media if no backlight), Switch Apps, Scrub Video, Media (tap play/pause, slide skip), or Off
- **Optional corner double-taps:** Top-left mute/unmute, top-right screenshot toolbar (`⌘⇧5`)
- **Controls:** Haptics (Off/Light/Medium/Strong), Precision Control, Freeze Cursor while sliding, Bottom Quarter Only, Swap Sides, Edge Width (Narrow/Standard/Wide), Hold-to-Slide Key, 3-finger tap middle click, Per-app Pause, Launch at Login (macOS 13+), Sleep/Wake & Magic Trackpad reconnect
- **HUD:** Native translucent top-right `NSPanel` overlay

## Security & Privacy
- **Zero network access** (no `URLSession`, telemetry, analytics, updater, or licensing; `com.apple.security.network.client` and `.server` are `false`).
- **No keylogging** (`CursorFreezer`'s `CGEventTap` never listens to `.keyDown`/`.keyUp`; Hold-to-Slide only reads modifier flags via `CGEventSource.flagsState`).
- **Zero third-party dependencies** — pure Apple frameworks.
- Settings stored locally in `UserDefaults`.

## Build & Install (on your Mac)
Requires macOS 12+ and Xcode Command Line Tools (`xcode-select --install`).

```bash
chmod +x build.sh
./build.sh
cp -R build/EdgeSlide.app /Applications/
open /Applications/EdgeSlide.app
```

On first launch, grant **Accessibility** permission in **System Settings → Privacy & Security → Accessibility**.

> **Note:** External monitor DDC brightness control is intentionally omitted from the zero-dependency v1 to keep compilation reliable across macOS versions without unstable private `IOAVService` bindings. It can be added cleanly as an optional module later.
