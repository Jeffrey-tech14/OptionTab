<p align="center">
  <img src="Resources/AppIcon.iconset/icon_128x128.png" alt="OptionTab app icon" width="96">
</p>

<h1 align="center">OptionTab</h1>

OptionTab is a macOS window switcher. Hold Option and press Tab to browse
recently used windows, then release the modifier or click a window to switch to
it. Hold Option and press backtick to limit the switcher to windows from the
frontmost app.

The interface uses AppKit's native Liquid Glass views. **OptionTab requires
macOS Tahoe 26.0 or later**: `NSGlassEffectView` is a macOS 26 API, and the
switcher and settings window use it directly without an older-system fallback.

## Features

- Switch between windows in most-recently-used order, across apps or within
  the current app.
- Show live window previews, with static snapshots as a fallback; previews can
  also be disabled in settings.
- Include minimized windows and windows belonging to hidden apps.
- Navigate with the keyboard or mouse, and optionally close, minimize, hide,
  or quit an app from the switcher.
- Customize the trigger modifier, display, previews, window labels, animations,
  and startup behavior in Settings.
- Show browser profile and app-instance badges when they can be inferred from
  window titles.

## Requirements

### To run

- A Mac running **macOS Tahoe 26.0 or later**.
- Accessibility permission for the global keyboard shortcut and window
  activation.
- Screen Recording permission for window previews. Without it, previews may
  not be available.

The app prompts for Accessibility and Screen Recording access on launch. The
menu bar status and **Run Self-Test…** report the current permission and
capture status. Input Monitoring is only noted as a possible fallback if the
keyboard event tap does not work after Accessibility is enabled.

### To build

- A Mac with **Xcode 26 or later** and the macOS 26 SDK. Apple's Xcode 26
  system requirements list macOS Sequoia 15.6 or later as the host requirement
  for Xcode 26; the built app itself still needs macOS 26 or later.
- Alternatively, compatible Xcode Command Line Tools that provide the macOS
  26 SDK and Swift compiler. The build script also uses the macOS `iconutil`
  and `codesign` tools.
- Git is needed only to clone the repository.

The included build script currently targets **Intel (`x86_64`) only**. On
Apple silicon, running that build requires Rosetta 2. It does not currently
produce an Apple-silicon-native or universal binary. The script ad-hoc signs
the app for local use; it does not notarize it for distribution.

## Build and run

From the project directory:

```sh
./build.sh
open build/OptionTab.app
```

The script compiles the Swift sources, creates the app bundle, converts the
icon set, and applies an ad-hoc signature. It recreates the `build/` output
directory on each build.

## How the code is organized

- [`Sources/main.swift`](Sources/main.swift) creates the `NSApplication`,
  installs the app delegate, and starts the event loop. The app runs as a
  menu-bar accessory rather than a regular Dock app.
- [`Sources/Windows.swift`](Sources/Windows.swift) lists on-screen and
  accessibility-confirmed minimized/hidden windows, tracks most-recently-used
  order, parses browser-title profile labels, and raises the selected window.
  It combines Core Graphics window information with Accessibility APIs.
- [`Sources/Switcher.swift`](Sources/Switcher.swift) contains the global
  keyboard event tap, application/menu-bar behavior, switcher window and
  selection UI, window actions, animations, and ScreenCaptureKit preview
  streams. AppKit `NSGlassEffectView` provides the glass surfaces and selection
  ring; Core Animation renders and animates the thumbnail cards.
- [`Sources/Settings.swift`](Sources/Settings.swift) builds the native
  preferences window and its General, Appearance, Windows, and Animations
  pages. It also integrates login-at-startup and permission shortcuts.
- [`Sources/Prefs.swift`](Sources/Prefs.swift) reads and writes
  `UserDefaults` preferences and resolves the animation level and transition
  style.
- [`Info.plist`](Info.plist) defines the app bundle metadata, permissions
  description, and minimum macOS version.
- [`build.sh`](build.sh) compiles and packages the app without an Xcode project.

## Shortcuts and controls

- **Option-Tab**: open or advance through windows.
- **Shift-Option-Tab**: move backward.
- **Option-backtick**: switch among windows of the frontmost app when the
  default app-only shortcut is enabled.
- **Left/Right Arrow**: move selection while the switcher is open.
- **Return/Enter or click**: activate the selected window.
- **Escape**: cancel and return focus to the previous app.
- **W / M / H / Q**: close the selected window, minimize it, hide its app, or
  quit its app, respectively, when window actions are enabled.
- **Middle-click** a thumbnail: close that window.

The trigger modifier can be changed to Control in Settings. The switcher is
limited to 30 windows per session.

## Privacy and permissions

OptionTab captures window images locally to display previews. It uses
Accessibility APIs to observe/raise windows and handle the global shortcut,
and ScreenCaptureKit to capture preview images. The app does not include a
network service or send captured images elsewhere.
# OptionTab
