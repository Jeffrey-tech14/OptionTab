import Cocoa
import ScreenCaptureKit
import ApplicationServices
import QuartzCore

// MARK: - Event tap

final class KeyTap {
    private var tap: CFMachPort?
    private var swallowed = Set<Int64>()

    var isRunning: Bool { if let t = tap { return CGEvent.tapIsEnabled(tap: t) } else { return false } }

    @discardableResult
    func install() -> Bool {
        if isRunning { return true }
        func bit(_ t: CGEventType) -> CGEventMask { CGEventMask(1) << CGEventMask(t.rawValue) }
        let mask = bit(.keyDown) | bit(.keyUp) | bit(.flagsChanged)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<KeyTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: cb,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    fileprivate func handle(_ type: CGEventType, _ e: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(e)
        let sw = Switcher.shared
        let trig = Prefs.triggerFlag
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            if sw.isVisible && !CGEventSource.flagsState(.combinedSessionState).contains(trig) { sw.commit() }
            return pass

        case .keyDown:
            let key = e.getIntegerValueField(.keyboardEventKeycode)
            let f = e.flags
            let others = [CGEventFlags.maskCommand, .maskControl, .maskAlternate].filter { $0 != trig }
            let isTab = key == 48, isGrave = key == 50 && Prefs.appOnlyShortcut
            if (isTab || isGrave) && f.contains(trig) && !others.contains(where: { f.contains($0) }) {
                swallowed.insert(key)
                let shift = f.contains(.maskShift)
                if sw.isVisible { sw.move(shift ? -1 : 1) } else { sw.start(forward: !shift, appOnly: isGrave) }
                return nil
            }
            guard sw.isVisible else { return pass }
            swallowed.insert(key)
            switch key {
            case 53: sw.cancel()                                   // esc
            case 36, 76: sw.commit()                               // return / enter
            case 123: sw.move(-1)                                  // left
            case 124: sw.move(1)                                   // right
            case 13 where Prefs.windowActions: sw.perform(.close)  // W
            case 46 where Prefs.windowActions: sw.perform(.minimize) // M
            case 4 where Prefs.windowActions: sw.perform(.hide)    // H
            case 12 where Prefs.windowActions: sw.perform(.quit)   // Q
            default: break
            }
            return nil

        case .keyUp:
            let key = e.getIntegerValueField(.keyboardEventKeycode)
            return swallowed.remove(key) != nil ? nil : pass

        case .flagsChanged:
            if sw.isVisible && !e.flags.contains(trig) { sw.commit() }
            return pass

        default:
            return pass
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let keyTap = KeyTap()
    var statusItem: NSStatusItem!
    var timer: Timer?
    var ticks = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "OptionTab")
        let menu = NSMenu(); menu.delegate = self
        statusItem.menu = menu
        applyMenuBar()

        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }

        MRU.shared.seed()
        keyTap.install()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            MRU.shared.poll()
        }
        timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            MRU.shared.poll()
            self.ticks += 1
            if self.ticks % 4 == 0, !self.keyTap.isRunning, AXIsProcessTrusted() { self.keyTap.install() }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsController.show()
        return true
    }

    func applyMenuBar() { statusItem?.isVisible = Prefs.bool("menuBar", true) }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        func status(_ ok: Bool, _ s: String) -> NSMenuItem {
            let i = NSMenuItem(title: (ok ? "✅ " : "❌ ") + s, action: nil, keyEquivalent: ""); i.isEnabled = false; return i
        }
        menu.addItem(status(AXIsProcessTrusted(), "Accessibility"))
        menu.addItem(status(CGPreflightScreenCaptureAccess(), "Screen Recording"))
        menu.addItem(status(keyTap.isRunning, "Key tap running"))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettings), ","))
        menu.addItem(item("Run Self-Test…", #selector(selfTest)))
        menu.addItem(.separator())
        menu.addItem(item("Quit OptionTab", #selector(quit), "q"))
    }

    private func item(_ t: String, _ a: Selector, _ key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: t, action: a, keyEquivalent: key); i.target = self; return i
    }

    @objc func openSettings() { SettingsController.show() }
    @objc func quit() { NSApp.terminate(nil) }

    @objc func selfTest() {
        Task {
            let text = await runSelfTest()
            await MainActor.run {
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = "OptionTab self-test"
                a.informativeText = text
                a.runModal()
            }
        }
    }

    func runSelfTest() async -> String {
        var out: [String] = []
        func line(_ ok: Bool, _ s: String) { out.append((ok ? "✅ " : "❌ ") + s) }

        line(AXIsProcessTrusted(), "Accessibility (key tap + raising windows)")
        line(CGPreflightScreenCaptureAccess(), "Screen Recording (previews)")
        line(keyTap.isRunning, "Key event tap installed and enabled")
        out.append("ℹ️ Input Monitoring: " + (CGPreflightListenEventAccess() ? "granted" : "not granted (only needed if the key tap fails with Accessibility on)"))

        let wins = listWindows()
        line(!wins.isEmpty, "Windows enumerated: \(wins.count) (\(wins.filter { $0.state == .minimized }.count) minimized, \(wins.filter { $0.state == .hidden }.count) hidden-app)")
        out.append("ℹ️ Recent order: " + wins.prefix(4).map { "\($0.appName)" }.joined(separator: " → "))
        if let b = wins.first(where: { $0.badge != nil }) { out.append("ℹ️ Badge found: \(b.appName) → “\(b.badge!)”") }

        if let w = wins.first(where: { $0.state == .normal }) {
            line(axWindow(for: w) != nil, "Accessibility can find window \(w.id) of \(w.appName) (needed to raise it)")
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                if let sc = content.windows.first(where: { $0.windowID == w.id }) {
                    let cfg = SCStreamConfiguration(); cfg.width = 220; cfg.height = 140
                    let img = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: sc), configuration: cfg)
                    line(true, "Capture OK (\(img.width)×\(img.height) px)")
                    let feed = LiveFeed { _ in }
                    let started = await feed.start(sc, size: CGSize(width: 220, height: 140), fps: 10)
                    line(started, "Live stream starts")
                    feed.stop()
                } else { line(false, "ScreenCaptureKit did not list window \(w.id)") }
            } catch { line(false, "Capture failed: \(error.localizedDescription)") }
        }
        if let m = wins.first(where: { $0.state == .minimized }) {
            out.append("ℹ️ Minimized window found: \(m.appName) — try selecting it; a static preview may or may not be available.")
        }
        return out.joined(separator: "\n")
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
