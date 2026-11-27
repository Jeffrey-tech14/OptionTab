import Cocoa
import ScreenCaptureKit
import CoreMedia
import CoreVideo

// MARK: - Theme

struct Theme {
    let isDark: Bool
    let border: CGColor
    let fill: CGColor
    let text: CGColor
    let panelBorder: CGColor
    let selFill: CGColor
    let accent: CGColor

    init(_ appearance: NSAppearance) {
        isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        // The native NSGlassEffectView owns the surface.
        // Cards and selection layers must not paint another material over it.
        border = NSColor.clear.cgColor
        fill = NSColor.clear.cgColor
        panelBorder = NSColor.clear.cgColor
        selFill = NSColor.clear.cgColor

        var resolvedText = NSColor.labelColor.cgColor
        var resolvedAccent = NSColor.controlAccentColor.cgColor

        appearance.performAsCurrentDrawingAppearance {
            resolvedText = NSColor.labelColor.cgColor
            resolvedAccent = NSColor.controlAccentColor.cgColor
        }

        text = resolvedText
        accent = resolvedAccent
    }
}

// MARK: - Layout

// Two modes:
//  • Popup mode (compact = true): each card is just the thumbnail. The glass selector hugs the thumbnail
//    with a small uniform padding, and the window name appears in a glass popup above the bar.
//  • Inline mode (compact = false): each card = padding | title row (icon + title) | thumbnail | padding,
//    and the selector outlines the whole card.

struct Layout {
    var thumbH: CGFloat
    var showTitle: Bool
    var compact: Bool = false

    let titleH: CGFloat = 28
    let titleGap: CGFloat = 6
    let gap: CGFloat = 8
    let selectedScale: CGFloat = 1.045

    /// Uniform padding between the thumbnail and the glass selector (popup mode).
    let ringPad: CGFloat = 6

    // Popup geometry. The popup lives in a transparent strip above the bar, inside the same window.
    static let popupH: CGFloat = 30
    static let popupGap: CGFloat = 8
    static let stripH: CGFloat = popupH + popupGap + 4

    var cellPad: CGFloat { compact ? 10 : 13 }
    var padding: CGFloat { compact ? 16 : 24 }

    var titleBlock: CGFloat { showTitle ? titleH + titleGap : 0 }
    var cellH: CGFloat { cellPad * 2 + titleBlock + thumbH }
    var barH: CGFloat { cellH + 2 * padding }
}

// MARK: - Card (fixed height; width follows the window's aspect ratio)

final class Card {
    let win: WinInfo
    let cellW: CGFloat
    let root = CALayer()
    let thumb = CALayer()
    let placeholder = CALayer()

    init(win: WinInfo, layout: Layout, theme: Theme, scale: CGFloat) {
        let th = layout.thumbH, pad = layout.cellPad
        let ar = max(win.bounds.width, 1) / max(win.bounds.height, 1)
        let boxW = min(max(th * ar, max(th * 0.75, 120)), th * 2.4)

        self.win = win
        self.cellW = boxW + 2 * pad

        root.bounds = CGRect(x: 0, y: 0, width: cellW, height: layout.cellH)

        let fw = min(boxW, th * ar), fh = fw / ar
        thumb.frame = CGRect(x: pad + (boxW - fw) / 2, y: pad + (th - fh) / 2, width: fw, height: fh)
        thumb.cornerRadius = 20
        thumb.cornerCurve = .continuous
        thumb.masksToBounds = true

        // Let the captured window image remain the only thumbnail surface.
        // No card fill, fake material, or decorative border.
        thumb.borderWidth = 0
        thumb.borderColor = nil
        thumb.backgroundColor = nil
        thumb.contentsGravity = .resize
        thumb.minificationFilter = .trilinear
        thumb.contentsScale = scale

        if win.state != .normal { thumb.opacity = 0.7 }

        root.addSublayer(thumb)

        let icon = cgImage(win.icon)
        let iconSize = Prefs.iconsOnly ? min(fw, fh) * 0.6 : 48

        placeholder.bounds = CGRect(x: 0, y: 0, width: iconSize, height: iconSize)
        placeholder.position = CGPoint(x: fw / 2, y: fh / 2)
        placeholder.contents = icon
        placeholder.contentsScale = scale
        thumb.addSublayer(placeholder)

        var tags: [String] = []
        if Prefs.showBadges, let b = win.badge { tags.append(b) }
        if win.state == .minimized { tags.append("Minimized") }
        if win.state == .hidden { tags.append("Hidden") }

        if !tags.isEmpty {
            let text = tags.joined(separator: " · ")
            let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            let w = min(fw - 12, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 14)

            let pill = CATextLayer()
            pill.frame = CGRect(x: 6, y: 6, width: max(w, 20), height: 16)
            pill.string = text
            pill.font = font
            pill.fontSize = 10
            pill.foregroundColor = NSColor.white.cgColor
            pill.backgroundColor = nil
            pill.alignmentMode = .center
            pill.contentsScale = scale
            thumb.addSublayer(pill)
        }

        // Inline mode only: the title row lives inside the card.
        if layout.showTitle {
            let rowY = layout.cellH - pad - layout.titleH
            var x = pad

            if Prefs.showAppIcon {
                let small = CALayer()
                small.frame = CGRect(x: pad, y: rowY + (layout.titleH - 20) / 2, width: 20, height: 20)
                small.contents = icon
                small.contentsScale = scale
                root.addSublayer(small)
                x = pad + 27
            }

            let title = CATextLayer()
            title.frame = CGRect(x: x, y: rowY + (layout.titleH - 18) / 2, width: cellW - pad - x, height: 18)
            title.string = win.title
            title.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            title.fontSize = 13
            title.foregroundColor = theme.text
            title.alignmentMode = .left
            title.contentsScale = scale
            root.addSublayer(title)
        }
    }
}

// MARK: - Live feed (one ScreenCaptureKit stream per window)

final class LiveFeed: NSObject, SCStreamOutput, SCStreamDelegate {
    static let queue = DispatchQueue(label: "optiontab.live", qos: .userInteractive)

    private var stream: SCStream?
    private var alive = true
    private let onFrame: (AnyObject) -> Void

    init(onFrame: @escaping (AnyObject) -> Void) { self.onFrame = onFrame }

    func start(_ w: SCWindow, size: CGSize, fps: Int) async -> Bool {
        let cfg = SCStreamConfiguration()
        cfg.width = max(1, Int(size.width)); cfg.height = max(1, Int(size.height))
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        cfg.queueDepth = 3
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))

        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg, delegate: self)

        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: LiveFeed.queue)
            try await s.startCapture()
            stream = s
            return true
        } catch { return false }
    }

    func stop() {
        alive = false
        let s = stream; stream = nil
        Task { try? await s?.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard alive, type == .screen, CMSampleBufferIsValid(sb) else { return }

        if let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) != .complete { return }

        guard let pb = CMSampleBufferGetImageBuffer(sb), let surf = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }

        let obj = surf as AnyObject
        DispatchQueue.main.async { [weak self] in if self?.alive == true { self?.onFrame(obj) } }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {}
}

// MARK: - Mouse-aware host view

final class PanelView: NSView {
    var onMove: ((CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onMiddle: ((CGPoint) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseMoved(with e: NSEvent) { onMove?(convert(e.locationInWindow, from: nil)) }
    override func mouseDown(with e: NSEvent) { onClick?(convert(e.locationInWindow, from: nil)) }
    override func otherMouseDown(with e: NSEvent) { onMiddle?(convert(e.locationInWindow, from: nil)) }
}

enum WinAction { case close, minimize, quit, hide }

// MARK: - Switcher

final class Switcher {
    static let shared = Switcher()

    private(set) var isVisible = false
    private var presented = false
    private var wins: [WinInfo] = []
    private var cards: [Card] = []
    private var cardX: [CGFloat] = []
    private var index = 0
    private var session = 0
    private var currentID: CGWindowID?
    private var appOnlyPid: pid_t?
    private var screen: NSScreen?
    private var layout = Layout(thumbH: 140, showTitle: true)
    private var barW: CGFloat = 0
    private var contentW: CGFloat = 0
    private var scrollX: CGFloat = 0
    private var scrolling = false

    /// true = names in a glass popup above the bar; false = names inside each thumbnail card.
    private var popupMode = true
    /// Popup mode AND at least one of "show titles" / "show app icon" is on.
    private var popupEnabled = true

    /// The app that was frontmost before the switcher activated OptionTab.
    /// Used to hand focus back when the switcher is cancelled.
    private var previousApp: NSRunningApplication?

    private let panel: NSWindow
    private let host = PanelView()
    private let stage = CALayer()
    private let viewport = CALayer()
    private let content = CALayer()
    private let edgeMask = CAGradientLayer()

    /// The very back glass surface (the bar).
    private let backGlass = NSGlassEffectView()
    private var barHeightConstraint: NSLayoutConstraint?

    /// The window-name popup: glass + icon + title, floating above the bar.
    private let popupGlass = NSGlassEffectView()
    private let popupIcon = NSImageView()
    private let popupLabel = NSTextField(labelWithString: "")

    /// The selector: a real Liquid Glass view that sits BELOW `host`,
    /// so the card layers draw on top of it and clicks still reach `host`.
    private lazy var glassRing: NSGlassEffectView = {
        let v = NSGlassEffectView()
        v.wantsLayer = true
        v.style = .clear                                       // see-through glass
        v.cornerRadius = 20
        return v
    }()

    private var feeds: [LiveFeed] = []
    private var scMap: [CGWindowID: SCWindow] = [:]
    private var overlay: NSPanel?

    init() {
        // Match SettingsController's actual NSWindow configuration.
        // This is a regular titled macOS window, not an NSPanel/non-activating panel.
        panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 790, height: 590),
            styleMask: [
                .titled,
                .closable,
                .miniaturizable,
                .resizable,
                .fullSizeContentView
            ],
            backing: .buffered,
            defer: false
        )

        panel.title = "OptionTab"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.toolbar = nil

        // Hide all three standard title-bar controls, leaving the title-bar
        // and full-size-content window structure intact.
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        // Settings uses the normal window level and does not force all-spaces
        // or popup-panel behaviour. Keep this a conventional NSWindow.
        panel.level = .normal
        panel.hasShadow = false

        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        stage.backgroundColor = nil
        viewport.backgroundColor = nil
        content.backgroundColor = nil

        host.layer?.addSublayer(stage)
        stage.addSublayer(viewport)
        viewport.addSublayer(content)
        viewport.masksToBounds = true

        edgeMask.startPoint = CGPoint(x: 0, y: 0.5)
        edgeMask.endPoint = CGPoint(x: 1, y: 0.5)
        edgeMask.colors = [
            NSColor.clear.cgColor,
            NSColor.black.cgColor,
            NSColor.black.cgColor,
            NSColor.clear.cgColor
        ]

        // transparent root -> [ back glass (the bar) , popup glass (above the bar) ]
        panel.contentView = makeClearSelectorSurface(hosting: host)

        host.onMove = { [weak self] p in self?.hover(p) }
        host.onClick = { [weak self] p in self?.click(p) }
        host.onMiddle = { [weak self] p in
            if let i = self?.cardIndex(at: p) {
                self?.perform(.close, at: i)
            }
        }
    }

    /// root (clear)
    ///  ├─ backGlass (.clear), pinned to the bottom, height = bar height
    ///  │    └─ glassContent: glassRing (below) + host (above)
    ///  └─ popupGlass (.clear), in the transparent strip above the bar
    private func makeClearSelectorSurface(hosting host: NSView) -> NSView {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor

        let glassContent = NSView()
        glassContent.wantsLayer = true
        glassContent.layer?.backgroundColor = NSColor.clear.cgColor

        host.translatesAutoresizingMaskIntoConstraints = false
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor

        // Ring first (below), host second (above).
        glassContent.addSubview(glassRing)
        glassContent.addSubview(host)

        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: glassContent.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: glassContent.trailingAnchor),
            host.topAnchor.constraint(equalTo: glassContent.topAnchor),
            host.bottomAnchor.constraint(equalTo: glassContent.bottomAnchor)
        ])

        let glass = backGlass
        glass.style = .clear
        glass.cornerRadius = 40
        glass.wantsLayer = true
        glass.layer?.masksToBounds = true
        glass.contentView = glassContent
        glass.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(glass)

        // The bar is pinned to the bottom of the window; its height is set in buildLayout.
        // Any extra window height above it is the transparent popup strip.
        let h = glass.heightAnchor.constraint(equalToConstant: 200)
        barHeightConstraint = h

        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            glass.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            h
        ])

        // Popup: same window (so the glass renders in the key window), frame-positioned.
        popupGlass.style = .clear
        popupGlass.cornerRadius = Layout.popupH / 2
        popupGlass.wantsLayer = true

        let popupContent = NSView()
        popupContent.wantsLayer = true
        popupContent.layer?.backgroundColor = NSColor.clear.cgColor

        popupIcon.imageScaling = .scaleProportionallyUpOrDown

        popupLabel.font = .systemFont(ofSize: 13, weight: .medium)
        popupLabel.textColor = .labelColor
        popupLabel.alignment = .left
        popupLabel.cell?.usesSingleLineMode = true

        popupContent.addSubview(popupIcon)
        popupContent.addSubview(popupLabel)
        popupGlass.contentView = popupContent
        popupGlass.isHidden = true

        root.addSubview(popupGlass)

        return root
    }

    // MARK: Helpers

    private func spring(_ l: CALayer, _ keyPath: String, from: Any?, to: Any,
                        delay: CFTimeInterval = 0, stiffness: CGFloat = 320, damping: CGFloat = 26) {
        guard motionLevel() == 2 else { return }

        let a = CASpringAnimation(keyPath: keyPath)
        a.fromValue = from; a.toValue = to
        a.mass = 1; a.stiffness = stiffness; a.damping = damping
        a.duration = a.settlingDuration

        if delay > 0 { a.beginTime = CACurrentMediaTime() + delay; a.fillMode = .backwards }

        l.add(a, forKey: keyPath)
    }

    private func noActions(_ body: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); body(); CATransaction.commit()
    }

    private func scaleOf(_ l: CALayer) -> CGFloat {
        CGFloat(((l.presentation() ?? l).value(forKeyPath: "transform.scale") as? Double) ?? 1)
    }

    private func pickScreen(_ all: [WinInfo]) -> NSScreen {
        let screens = NSScreen.screens

        switch Prefs.screen {
        case "main": return NSScreen.main ?? screens[0]
        case "active":
            if let f = all.first {
                let r = cgToCocoa(f.bounds)
                if let s = screens.first(where: { NSMouseInRect(CGPoint(x: r.midX, y: r.midY), $0.frame, false) }) { return s }
            }
        default: break
        }

        let m = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main ?? screens[0]
    }

    /// Hands focus back to whatever app was frontmost before the switcher opened.
    /// Needed on cancel (and "already in that window") because the panel is now key
    /// and OptionTab is the active app while the switcher is showing.
    private func restorePreviousFocus() {
        let app = previousApp
        previousApp = nil
        guard let app, !app.isTerminated else { return }
        app.activate()
    }

    // MARK: Start / layout / present

    func start(forward: Bool, appOnly: Bool) {
        // Capture the frontmost app BEFORE we activate ourselves in present().
        let front = NSWorkspace.shared.frontmostApplication
        let pid = appOnly ? front?.processIdentifier : nil

        let all = listWindows(appOnly: pid)
        guard !all.isEmpty else { return }

        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }

        currentID = rawWindows(options: [.optionOnScreenOnly, .excludeDesktopElements], firstOnly: true).first?.id
        appOnlyPid = pid
        screen = pickScreen(all)

        let startIdx = all.count == 1 ? 0 : (forward ? (Prefs.startAtPrevious ? 1 : 0) : all.count - 1)
        buildLayout(all, startIndex: startIdx)

        isVisible = true
        presented = false
        session += 1

        let delay = Prefs.showDelay

        if delay <= 0 { present(animated: true) }
        else {
            let s = session
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isVisible, self.session == s, !self.presented else { return }
                self.present(animated: true)
            }
        }
    }

    private func buildLayout(_ all: [WinInfo], startIndex: Int) {
        guard let screen else { return }

        // Name display mode: "popup" (default) or "inline".
        popupMode = Prefs.str("nameMode", "popup") == "popup"
        let wantsNames = Prefs.showTitles || Prefs.showAppIcon
        popupEnabled = popupMode && wantsNames

        layout = Layout(thumbH: Prefs.thumbHeight,
                        showTitle: !popupMode && wantsNames,
                        compact: popupMode)

        // Selector corners: concentric with the thumbnail in popup mode, card-sized in inline mode.
        glassRing.cornerRadius = popupMode ? 20 + layout.ringPad : 20

        wins = Array(all.prefix(30))
        index = min(max(startIndex, 0), wins.count - 1)

        switch Prefs.theme {
        case "light": panel.appearance = NSAppearance(named: .aqua)
        case "dark": panel.appearance = NSAppearance(named: .darkAqua)
        default: panel.appearance = nil
        }

        let theme = Theme(panel.effectiveAppearance)
       applyBackTint(theme)

        let scale = screen.backingScaleFactor
        let H = layout.barH

        barHeightConstraint?.constant = H

        noActions {
            content.sublayers = nil
            stage.transform = CATransform3DIdentity

            // Cards: fixed height, width follows each window's aspect ratio.
            cards = wins.map { Card(win: $0, layout: layout, theme: theme, scale: scale) }
            cardX = []

            var x = layout.padding
            for c in cards {
                cardX.append(x)
                x += c.cellW + layout.gap
            }

            contentW = x - layout.gap + layout.padding
            barW = min(contentW, (screen.frame.width * 0.92).rounded())
            scrolling = contentW > barW + 0.5
            scrollX = scrolling ? scrollTarget(for: index) : 0

            stage.frame = CGRect(x: 0, y: 0, width: barW, height: H)
            viewport.frame = stage.bounds
            content.bounds = CGRect(x: 0, y: 0, width: contentW, height: H)
            content.position = CGPoint(x: contentW / 2 - scrollX, y: H / 2)

            if scrolling {
                let f = min(0.1, 30 / barW)
                edgeMask.locations = [0, NSNumber(value: Double(f)), NSNumber(value: Double(1 - f)), 1]
                edgeMask.frame = viewport.bounds
                viewport.mask = edgeMask
            } else { viewport.mask = nil }

            for (i, c) in cards.enumerated() {
                c.root.position = CGPoint(x: cardX[i] + c.cellW / 2, y: layout.padding + layout.cellH / 2)
                content.addSublayer(c.root)
            }

            cards[index].root.transform = CATransform3DMakeScale(layout.selectedScale, layout.selectedScale, 1)
        }

        // The glass selector and popup are views, so they are placed outside the layer transaction.
        positionGlassRing(animated: false)

        // The bar stays vertically centered; in popup mode the window grows upward
        // by a transparent strip that holds the popup.
        let strip = popupEnabled ? Layout.stripH : 0
        let sf = screen.frame
        let totalWidth = barW

        panel.setFrame(
            CGRect(x: sf.midX - totalWidth / 2, y: sf.midY - H / 2,
                   width: totalWidth, height: H + strip),
            display: false
        )
    }

    /// A very small tint on the back glass (and a slightly stronger one on the popup, for text legibility)
    /// that flips with the theme.
    private func applyBackTint(_ theme: Theme) { 
        NSColor.black.withAlphaComponent(0.10)

        popupGlass.tintColor = NSColor.black.withAlphaComponent(0.05)
    }

    /// The selector's frame in bar coordinates (before the scroll offset is applied).
    /// Popup mode: the thumbnail (at its selected scale) outset by a uniform `ringPad`.
    /// Inline mode: the whole card.
    private func ringRect(for i: Int) -> CGRect {
        let c = cards[i]
        let center = c.root.position

        if !popupMode {
            return CGRect(x: center.x - c.cellW / 2, y: center.y - layout.cellH / 2,
                          width: c.cellW, height: layout.cellH)
        }

        // Thumbnail frame in content coordinates.
        let origin = CGPoint(x: center.x - c.cellW / 2, y: center.y - layout.cellH / 2)
        let t = c.thumb.frame.offsetBy(dx: origin.x, dy: origin.y)

        // The selected card is scaled about its center, so scale the thumbnail rect the same way.
        let s = layout.selectedScale
        let tc = CGPoint(x: center.x + (t.midX - center.x) * s,
                         y: center.y + (t.midY - center.y) * s)

        let w = t.width * s + layout.ringPad * 2
        let h = t.height * s + layout.ringPad * 2

        return CGRect(x: tc.x - w / 2, y: tc.y - h / 2, width: w, height: h)
    }

    /// Moves the glass selector (and its popup) to the selected card, accounting for the scroll offset.
    private func positionGlassRing(animated: Bool, stiffness: CGFloat = 420) {
        guard cards.indices.contains(index), let layer = glassRing.layer else { return }

        let target = ringRect(for: index).offsetBy(dx: -scrollX, dy: 0)

        let fromPos = layer.presentation()?.position ?? layer.position
        let fromBounds = layer.presentation()?.bounds ?? layer.bounds

        noActions { glassRing.frame = target }

        if animated {
            spring(layer, "position", from: NSValue(point: fromPos), to: NSValue(point: layer.position), stiffness: stiffness, damping: 30)
            spring(layer, "bounds", from: NSValue(rect: fromBounds), to: NSValue(rect: layer.bounds), stiffness: stiffness, damping: 30)
        }

        updatePopup(ringFrame: target, animated: animated, stiffness: stiffness)
    }

    /// Fills the popup with the selected window's icon and title, and slides it above the selector.
    private func updatePopup(ringFrame: CGRect, animated: Bool, stiffness: CGFloat) {
        guard popupEnabled,
              cards.indices.contains(index),
              wins.indices.contains(index),
              let layer = popupGlass.layer
        else {
            popupGlass.isHidden = true
            return
        }

        let wasHidden = popupGlass.isHidden
        popupGlass.isHidden = false

        let info = wins[index]
        let showIcon = Prefs.showAppIcon
        let showText = Prefs.showTitles
        let title = info.title

        let font = popupLabel.font ?? NSFont.systemFont(ofSize: 13, weight: .medium)
        let h = Layout.popupH
        let hPad: CGFloat = 14
        let iconSide: CGFloat = 18
        let iconW: CGFloat = showIcon ? iconSide : 0
        let spacing: CGFloat = (showIcon && showText) ? 7 : 0
        let textW: CGFloat = showText ? ceil((title as NSString).size(withAttributes: [.font: font]).width) : 0

        let maxW = max(60, barW - 20)
        let w = min(maxW, textW + iconW + spacing + hPad * 2)

        popupIcon.isHidden = !showIcon
        popupIcon.image = info.icon
        popupIcon.frame = CGRect(x: hPad, y: (h - iconSide) / 2, width: iconSide, height: iconSide)

        popupLabel.isHidden = !showText
        popupLabel.stringValue = title
        popupLabel.frame = CGRect(x: hPad + iconW + spacing, y: (h - 17) / 2,
                                  width: max(0, w - hPad * 2 - iconW - spacing), height: 17)

        // Centered over the selector, clamped inside the bar's width.
        var x = ringFrame.midX - w / 2
        x = min(max(x, 10), max(10, barW - w - 10))
        let y = layout.barH + Layout.popupGap

        let fromPos = layer.presentation()?.position ?? layer.position

        noActions { popupGlass.frame = CGRect(x: x.rounded(), y: y, width: w.rounded(), height: h) }

        if animated && !wasHidden {
            spring(layer, "position", from: NSValue(point: fromPos), to: NSValue(point: layer.position), stiffness: stiffness, damping: 30)
        }
    }

    private func scrollTarget(for i: Int) -> CGFloat {
        guard scrolling else { return 0 }
        let mid = cardX[i] + cards[i].cellW / 2
        return min(max(mid - barW / 2, 0), contentW - barW)
    }

    private func present(animated: Bool) {
        presented = true

        let level = motionLevel()

        panel.alphaValue = animated ? 0 : 1

        // Option A: activate OptionTab and make the panel the key window.
        // NSGlassEffectView only renders its full Liquid Glass look while its
        // window is key and the app is active (same as the Settings window).
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = level == 0 ? 0 : 0.14
                panel.animator().alphaValue = 1
            }

            spring(stage, "transform.scale", from: 0.90, to: 1.0, stiffness: 230, damping: 23)

            for (i, c) in cards.enumerated() {
                let target = i == index ? layout.selectedScale : 1

                spring(c.root, "transform.scale", from: 0.86, to: target, delay: Double(min(i, 12)) * 0.018, stiffness: 285, damping: 21)

                if level == 2 {
                    let f = CABasicAnimation(keyPath: "opacity")
                    f.fromValue = 0; f.toValue = 1; f.duration = 0.18
                    f.beginTime = CACurrentMediaTime() + Double(min(i, 12)) * 0.02; f.fillMode = .backwards
                    c.root.add(f, forKey: "fadeIn")
                }
            }

            // The glass ring is a view, so fade it in with the view animator.
            if level > 0 {
                glassRing.alphaValue = 0
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.2
                    glassRing.animator().alphaValue = 1
                }
            }
        } else {
            glassRing.alphaValue = 1
        }

        startFeeds(session)
    }

    // MARK: Navigation

    func move(_ delta: Int) {
        guard isVisible, !cards.isEmpty else { return }
        let n = cards.count
        index = ((index + delta) % n + n) % n
        applySelection()
    }

    private func applySelection() {
        guard index < cards.count else { return }

        for (i, c) in cards.enumerated() {
            let to = i == index ? layout.selectedScale : 1
            let cur = scaleOf(c.root)

            if abs(cur - to) > 0.001 {
                noActions { c.root.transform = CATransform3DMakeScale(to, to, 1) }
                spring(c.root, "transform.scale", from: cur, to: to, stiffness: 380, damping: 22)
            }
        }

        let nx = scrollTarget(for: index)
        var didScroll = false

        if scrolling, abs(nx - scrollX) > 0.5 {
            let from = content.presentation()?.position ?? content.position
            scrollX = nx
            let to = CGPoint(x: contentW / 2 - scrollX, y: content.position.y)
            noActions { content.position = to }
            spring(content, "position", from: NSValue(point: from), to: NSValue(point: to), stiffness: 260, damping: 30)
            didScroll = true
        }

        // Must run after scrollX is updated. When the bar scrolls, match the
        // content spring (260) so the ring doesn't run ahead of its card.
        positionGlassRing(animated: true, stiffness: didScroll ? 300 : 420)
    }

    // MARK: Mouse

    private func cardIndex(at p: CGPoint) -> Int? {
        guard p.y >= 0, p.y <= layout.barH else { return nil }

        let x = p.x + scrollX
        let g = layout.gap / 2

        for (i, c) in cards.enumerated() where x >= cardX[i] - g && x <= cardX[i] + c.cellW + g { return i }

        return nil
    }

    /// Hover only moves focus (like the Tab key); nothing switches until you click or release the modifier.
    private func hover(_ p: CGPoint) {
        guard isVisible, presented, Prefs.hoverSelect, let i = cardIndex(at: p), i != index else { return }
        index = i
        applySelection()
    }

    private func click(_ p: CGPoint) {
        guard isVisible, presented, let i = cardIndex(at: p) else { return }
        index = i
        commit()
    }

    // MARK: Commit / cancel / actions

    func commit() {
        guard isVisible, index < wins.count else { return }

        let target = wins[index]

        // Already in that window: nothing to switch, but we must give focus back.
        if target.id == currentID {
            hide()
            restorePreviousFocus()
            return
        }

        let style = presented ? transitionStyle() : "none"
        var from: CGRect?
        var contents: Any?

        if style != "none" {
            let c = cards[index]
            let pl = c.thumb.presentation() ?? c.thumb
            let ps = stage.presentation() ?? stage

            contents = c.thumb.contents

            if contents != nil {
                from = ps.convert(pl.bounds, from: pl).offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
            }
        }

        MRU.shared.touch(target.id, hold: true)

        // Everything starts in the same frame: overlay transition, switcher fade, then the focus change.
        if let f = from {
            runTransition(style: style, from: f, target: target, contents: contents)
            noActions { cards[index].thumb.opacity = 0 }   // the overlay takes over this thumbnail
        }

        hide(duration: from != nil ? 0.2 : nil)

        // focusAsync activates the target's app, so previousApp is no longer needed.
        previousApp = nil
        focusAsync(target)
    }

    func cancel() {
        guard isVisible else { return }
        hide()
        restorePreviousFocus()
    }

    private func hide(duration: CFTimeInterval? = nil) {
        isVisible = false
        session += 1
        stopFeeds()

        guard presented else { panel.orderOut(nil); return }

        let d: CFTimeInterval = motionLevel() == 0 ? 0 : (duration ?? 0.14)

        CATransaction.begin()
        CATransaction.setAnimationDuration(d)
        stage.transform = CATransform3DMakeScale(0.94, 0.94, 1)
        CATransaction.commit()

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = d
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isVisible else { return }
            self.panel.orderOut(nil)
        })
    }

    /// "zoom": the thumbnail grows into the window's frame. "fade": the window image fades in at its final place.
    /// The overlay layer has no background, corner mask or fill: the snapshot's own alpha gives the window's real
    /// rounded corners, so nothing white shows in them. A full-resolution snapshot replaces the thumbnail mid-flight.
    private func runTransition(style: String, from: CGRect, target: WinInfo, contents: Any?) {
        let to = cgToCocoa(target.bounds)
        let u = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }

        let p = NSPanel(contentRect: u, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.level = .screenSaver; p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let v = NSView(frame: CGRect(origin: .zero, size: u.size))
        v.wantsLayer = true
        p.contentView = v

        let f = from.offsetBy(dx: -u.minX, dy: -u.minY), t = to.offsetBy(dx: -u.minX, dy: -u.minY)

        let l = CALayer()
        l.contents = contents
        l.contentsGravity = .resize
        l.minificationFilter = .trilinear
        l.magnificationFilter = .linear
        l.bounds = CGRect(origin: .zero, size: t.size)
        l.position = CGPoint(x: t.midX, y: t.midY)

        v.layer?.addSublayer(l)

        p.orderFrontRegardless()
        overlay = p

        let dur: Double

        if style == "zoom" {
            dur = 0.32
            let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)

            func anim(_ key: String, _ a: Any, _ b: Any) {
                let x = CABasicAnimation(keyPath: key)
                x.fromValue = a; x.toValue = b; x.duration = dur; x.timingFunction = timing
                l.add(x, forKey: key)
            }

            anim("position", NSValue(point: CGPoint(x: f.midX, y: f.midY)), NSValue(point: CGPoint(x: t.midX, y: t.midY)))
            anim("bounds", NSValue(rect: CGRect(origin: .zero, size: f.size)), NSValue(rect: CGRect(origin: .zero, size: t.size)))
        } else {
            dur = 0.2
            let x = CABasicAnimation(keyPath: "opacity")
            x.fromValue = 0; x.toValue = 1; x.duration = 0.16
            x.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(x, forKey: "opacity")
        }

        let scale = NSScreen.screens.first(where: { NSIntersectsRect($0.frame, to) })?.backingScaleFactor ?? 2
        let known = scMap[target.id]

        Task {
            var sc = known

            if sc == nil, let c = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) {
                sc = c.windows.first { $0.windowID == target.id }
            }

            guard let sc else { return }

            let cfg = SCStreamConfiguration()
            cfg.width = min(4096, max(1, Int(target.bounds.width * scale)))
            cfg.height = min(4096, max(1, Int(target.bounds.height * scale)))
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true

            if let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: sc), configuration: cfg) {
                await MainActor.run {
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    l.contents = img
                    CATransaction.commit()
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + dur) { [weak self] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                p.animator().alphaValue = 0
            }, completionHandler: {
                p.orderOut(nil)
                if self?.overlay === p { self?.overlay = nil }
            })
        }
    }

    func perform(_ a: WinAction, at i: Int? = nil) {
        let idx = i ?? index

        guard isVisible, idx < wins.count else { return }

        let w = wins[idx]

        switch a {
        case .close:
            if let p = axWindow(for: w) {
                var r: CFTypeRef?
                if AXUIElementCopyAttributeValue(p.win, kAXCloseButtonAttribute as CFString, &r) == .success, let b = r {
                    AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString)
                }
            }
        case .minimize:
            if let p = axWindow(for: w) { AXUIElementSetAttributeValue(p.win, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
        case .quit: NSRunningApplication(processIdentifier: w.pid)?.terminate()
        case .hide: NSRunningApplication(processIdentifier: w.pid)?.hide()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.rebuild() }
    }

    private func rebuild() {
        guard isVisible else { return }

        stopFeeds()

        let all = listWindows(appOnly: appOnlyPid)
        guard !all.isEmpty else { cancel(); return }

        buildLayout(all, startIndex: index)
        session += 1
        present(animated: false)
    }

    // MARK: Previews

    private func stopFeeds() { feeds.forEach { $0.stop() }; feeds = [] }

    private func deliver(_ surf: AnyObject, _ i: Int, _ s: Int) {
        guard session == s, i < cards.count else { return }

        let c = cards[i]

        noActions {
            c.thumb.contents = surf
            if c.placeholder.opacity != 0 { c.placeholder.opacity = 0 }
        }
    }

    private func startFeeds(_ s: Int) {
        guard CGPreflightScreenCaptureAccess(), !Prefs.iconsOnly else { return }

        let snapshot = wins
        let order = Array(snapshot.indices).sorted { abs($0 - index) < abs($1 - index) }
        let live = Prefs.live, fps = Prefs.liveFPS
        let scale = screen?.backingScaleFactor ?? 2
        let sizes = cards.map { CGSize(width: $0.thumb.bounds.width * scale, height: $0.thumb.bounds.height * scale) }

        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }

            var map = [CGWindowID: SCWindow]()
            for w in content.windows { map[w.windowID] = w }

            await MainActor.run { self.scMap = map }

            var liveCount = 0

            for i in order {
                let ok = await MainActor.run { self.isVisible && self.session == s }
                if !ok { return }

                guard let sc = map[snapshot[i].id], i < sizes.count else { continue }

                let px = sizes[i]

                if live, snapshot[i].state == .normal, liveCount < 16 {
                    liveCount += 1

                    let feed = LiveFeed { [weak self] surf in self?.deliver(surf, i, s) }

                    if await feed.start(sc, size: px, fps: fps) {
                        await MainActor.run { if self.isVisible && self.session == s { self.feeds.append(feed) } else { feed.stop() } }
                        continue
                    }
                }

                let cfg = SCStreamConfiguration()
                cfg.width = max(1, Int(px.width)); cfg.height = max(1, Int(px.height))
                cfg.showsCursor = false
                cfg.ignoreShadowsSingleWindow = true

                if let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: sc), configuration: cfg) {
                    await MainActor.run { self.deliver(img, i, s) }
                }
            }
        }
    }
}
