import Cocoa
import ApplicationServices

// Private but long-stable API: maps an AXUIElement window to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ identifier: UnsafeMutablePointer<CGWindowID>) -> AXError

enum WinState { case normal, minimized, hidden }

struct WinInfo {
    let id: CGWindowID
    let pid: pid_t
    let title: String
    let appName: String
    let bundleID: String
    let icon: NSImage?
    let bounds: CGRect          // CG (top-left origin) coordinates
    let state: WinState
    var badge: String?          // browser profile / instance label
    let z: Int
}

// MARK: - Most-recently-used order (per window, across all apps)

final class MRU {
    static let shared = MRU()
    private(set) var order: [CGWindowID] = []
    private var holdUntil: CFTimeInterval = 0

    func touch(_ id: CGWindowID, hold: Bool = false) {
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        if order.count > 400 { order.removeLast(order.count - 400) }
        if hold { holdUntil = CACurrentMediaTime() + 0.6 }   // ignore stale "front window" polls while the target is still coming forward
    }

    func prune(keeping alive: Set<CGWindowID>) { order.removeAll { !alive.contains($0) } }

    /// Follows whichever window is actually frontmost, however focus changed (click, Cmd+Tab, Dock, ...).
    func poll() {
        guard CACurrentMediaTime() > holdUntil, !Switcher.shared.isVisible else { return }
        if let id = rawWindows(options: [.optionOnScreenOnly, .excludeDesktopElements], firstOnly: true).first?.id, order.first != id {
            touch(id)
        }
    }

    func seed() { for r in rawWindows(options: [.optionOnScreenOnly, .excludeDesktopElements]).reversed() { touch(r.id) } }
}

// MARK: - Enumeration

struct RawWin { let id: CGWindowID; let pid: pid_t; let rect: CGRect; let name: String; let onScreen: Bool; let app: NSRunningApplication }

func rawWindows(options: CGWindowListOption, firstOnly: Bool = false) -> [RawWin] {
    guard let arr = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
    let me = ProcessInfo.processInfo.processIdentifier
    let excluded = Prefs.excluded
    var apps = [pid_t: NSRunningApplication?]()
    var out: [RawWin] = []
    for d in arr {
        guard let layer = d[kCGWindowLayer as String] as? Int, layer == 0,
              let id = d[kCGWindowNumber as String] as? CGWindowID,
              let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != me,
              let raw = d[kCGWindowBounds as String],
              let rect = CGRect(dictionaryRepresentation: raw as! CFDictionary),
              rect.width >= 100, rect.height >= 60,
              (d[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
        if apps[pid] == nil { apps[pid] = NSRunningApplication(processIdentifier: pid) }
        guard let app = apps[pid] ?? nil, app.activationPolicy == .regular else { continue }
        if !excluded.isEmpty,
           excluded.contains((app.localizedName ?? "").lowercased()) || excluded.contains((app.bundleIdentifier ?? "").lowercased()) { continue }
        out.append(RawWin(id: id, pid: pid, rect: rect, name: d[kCGWindowName as String] as? String ?? "",
                          onScreen: d[kCGWindowIsOnscreen as String] as? Bool ?? false, app: app))
        if firstOnly { break }
    }
    return out
}

private struct AXW { let minimized: Bool; let standard: Bool; let title: String }

private func axInfo(pid: pid_t) -> [CGWindowID: AXW] {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.3)
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
          let list = ref as? [AXUIElement] else { return [:] }
    var out: [CGWindowID: AXW] = [:]
    for el in list {
        var wid: CGWindowID = 0
        guard _AXUIElementGetWindow(el, &wid) == .success else { continue }
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXMinimizedAttribute as CFString, &v)
        let min = (v as? Bool) ?? false
        var s: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &s)
        let std = (s as? String) == (kAXStandardWindowSubrole as String)
        var t: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &t)
        out[wid] = AXW(minimized: min, standard: std, title: (t as? String) ?? "")
    }
    return out
}

/// Windows in MRU order. Off-screen windows count only if AX confirms they are minimized (or their app is hidden).
func listWindows(appOnly: pid_t? = nil) -> [WinInfo] {
    let raws = rawWindows(options: [.optionAll, .excludeDesktopElements])
    var ax: [pid_t: [CGWindowID: AXW]] = [:]
    var out: [WinInfo] = []
    for (z, r) in raws.enumerated() {
        if let only = appOnly, r.pid != only { continue }
        var state = WinState.normal
        var title = r.name
        if !r.onScreen {
            guard Prefs.showMinimized || Prefs.showHidden else { continue }
            if ax[r.pid] == nil { ax[r.pid] = axInfo(pid: r.pid) }
            guard let w = ax[r.pid]?[r.id], w.standard else { continue }
            if r.app.isHidden { guard Prefs.showHidden else { continue }; state = .hidden }
            else if w.minimized { guard Prefs.showMinimized else { continue }; state = .minimized }
            else { continue }                       // other Space / helper window
            if title.isEmpty { title = w.title }
        }
        let name = r.app.localizedName ?? "App"
        let bid = r.app.bundleIdentifier ?? ""
        let parsed = parseBrowserTitle(bundle: bid, title: title.isEmpty ? name : title)
        out.append(WinInfo(id: r.id, pid: r.pid, title: parsed.title, appName: name, bundleID: bid, icon: r.app.icon,
                           bounds: r.rect, state: state, badge: parsed.badge, z: z))
    }

    // Several running instances of one app (separate processes) and no profile label -> "Instance n".
    var pidsByBundle: [String: Set<pid_t>] = [:]
    for w in out { pidsByBundle[w.bundleID, default: []].insert(w.pid) }
    for i in out.indices where out[i].badge == nil {
        if let pids = pidsByBundle[out[i].bundleID], pids.count > 1, let n = pids.sorted().firstIndex(of: out[i].pid) {
            out[i].badge = "Instance \(n + 1)"
        }
    }

    if appOnly == nil { MRU.shared.prune(keeping: Set(raws.map { $0.id })) }
    var rank = [CGWindowID: Int]()
    for (i, id) in MRU.shared.order.enumerated() { rank[id] = i }
    out.sort {
        let a = rank[$0.id] ?? Int.max, b = rank[$1.id] ?? Int.max
        return a != b ? a < b : $0.z < $1.z
    }
    return out
}

// MARK: - Browser profile heuristic

private let browserNames = ["Google Chrome", "Chromium", "Brave", "Microsoft Edge", "Vivaldi", "Opera"]
private let browserBundles = ["com.google.chrome", "org.chromium", "com.brave.browser", "com.microsoft.edgemac", "com.vivaldi", "com.operasoftware"]

/// Chromium browsers put the profile in the window title ("Page - Google Chrome - Work"; Edge: "Page - Work - Microsoft Edge").
/// This is a heuristic on the title text, so it only labels windows where the browser actually includes the profile.
func parseBrowserTitle(bundle: String, title: String) -> (title: String, badge: String?) {
    let b = bundle.lowercased()
    guard browserBundles.contains(where: { b.hasPrefix($0) }) else { return (title, nil) }
    let parts = title.components(separatedBy: " - ").flatMap { $0.components(separatedBy: " – ") }.map { $0.trimmingCharacters(in: .whitespaces) }
    guard let k = parts.lastIndex(where: { p in browserNames.contains { p.hasPrefix($0) } }) else { return (title, nil) }
    let isEdge = parts[k].hasPrefix("Microsoft Edge")
    var badge: String?
    var pageParts = Array(parts[..<k])
    if parts[k].contains("Incognito") || parts[k].contains("InPrivate") { badge = "Incognito" }
    else if k + 1 < parts.count { badge = parts[(k + 1)...].joined(separator: " - ") }
    else if isEdge, k >= 2 { badge = pageParts.removeLast() }
    let page = pageParts.joined(separator: " - ")
    return (page.isEmpty ? title : page, badge)
}

// MARK: - Focus & AX helpers

func axWindow(for w: WinInfo) -> (app: AXUIElement, win: AXUIElement)? {
    let app = AXUIElementCreateApplication(w.pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
          let list = ref as? [AXUIElement] else { return nil }
    for el in list {
        var wid: CGWindowID = 0
        if _AXUIElementGetWindow(el, &wid) == .success, wid == w.id { return (app, el) }
    }
    return nil
}

func focus(_ w: WinInfo) {
    let running = NSRunningApplication(processIdentifier: w.pid)
    if running?.isHidden == true { running?.unhide() }
    if let p = axWindow(for: w) {
        AXUIElementSetAttributeValue(p.win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(p.win, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(p.win, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(p.app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    running?.activate(options: [.activateIgnoringOtherApps])
}

/// Raises the window off the main thread so a slow app can't stall the transition animation.
func focusAsync(_ w: WinInfo) {
    let running = NSRunningApplication(processIdentifier: w.pid)
    if running?.isHidden == true { running?.unhide() }
    DispatchQueue.global(qos: .userInteractive).async {
        if let p = axWindow(for: w) {
            AXUIElementSetAttributeValue(p.win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(p.win, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(p.win, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(p.app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        DispatchQueue.main.async { running?.activate(options: [.activateIgnoringOtherApps]) }
    }
}

func cgToCocoa(_ r: CGRect) -> CGRect {
    let h = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
}

func cgImage(_ img: NSImage?) -> CGImage? { img?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
