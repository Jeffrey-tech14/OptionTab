import Cocoa
import ServiceManagement
import QuartzCore

// MARK: - Action Retention

final class Act: NSObject {
    let f: (NSControl) -> Void

    init(_ f: @escaping (NSControl) -> Void) {
        self.f = f
    }

    @objc func fire(_ sender: NSControl) {
        f(sender)
    }
}

// MARK: - Themed Surface

/// A plain background surface whose color is re-resolved whenever the
/// view's effective appearance changes, so it follows Light / Dark / System.
final class ThemedSurface: NSView {
    /// 1 = solid. Lower it (e.g. 0.85) to let the desktop show through slightly.
    var opacity: CGFloat = 1 { didSet { needsDisplay = true } }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // Resolve the dynamic color under THIS view's appearance.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor
                .withAlphaComponent(opacity).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        needsDisplay = true   // re-runs updateLayer when light/dark flips
    }
}

// MARK: - Settings Controller

final class SettingsController: NSWindowController, NSWindowDelegate {

    static var shared: SettingsController?

    private var bag: [Act] = []

    private enum Page: String, CaseIterable {
        case general = "General"
        case appearance = "Appearance"
        case windows = "Windows"
        case animations = "Animations"

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .appearance: return "paintpalette"
            case .windows: return "macwindow"
            case .animations: return "sparkles"
            }
        }

        var subtitle: String {
            switch self {
            case .general:
                return "Configure how OptionTab behaves."
            case .appearance:
                return "Customize the look and feel of your switcher."
            case .windows:
                return "Control which windows appear in your switcher."
            case .animations:
                return "Fine-tune motion and transitions."
            }
        }
    }

    private var selectedPage: Page = .general

    private let sidebarButtons = NSStackView()
    private let contentHost = NSView()
    private let pageTitle = NSTextField(labelWithString: "")
    private let pageSubtitle = NSTextField(labelWithString: "")
    private var currentPageView: NSView?

    // MARK: - Window

    static func show() {
        if shared == nil {
            shared = SettingsController()
        }

        NSApp.activate(ignoringOtherApps: true)
        shared?.window?.makeKeyAndOrderFront(nil)
    }

    init() {
        let window = NSWindow(
            contentRect: NSRect(
                x: 0, y: 0,
                width: 790, height: 590
            ),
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

        window.title = "OptionTab"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.center()

        super.init(window: window)

        window.delegate = self
        window.minSize = NSSize(width: 680, height: 490)

        build()
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError()
    }

    func windowWillClose(_ notification: Notification) {
        SettingsController.shared = nil
    }

    // MARK: - Theme

    /// Applies the Theme preference (system / light / dark) to this window.
    /// Everything inside (right panel, glass sidebar, labels, controls) is
    /// dynamic and follows the window's appearance.
    private func applyTheme() {
        switch Prefs.theme {
        case "light": window?.appearance = NSAppearance(named: .aqua)
        case "dark": window?.appearance = NSAppearance(named: .darkAqua)
        default: window?.appearance = nil   // follow system
        }

        updateSidebarSelection()
    }

    // MARK: - Actions

    private func wire(
        _ control: NSControl,
        _ action: @escaping (NSControl) -> Void
    ) {
        let handler = Act(action)
        bag.append(handler)

        control.target = handler
        control.action = #selector(Act.fire(_:))
    }

    // MARK: - Typography

    private func heading(
        _ value: String,
        size: CGFloat,
        weight: NSFont.Weight = .regular
    ) -> NSTextField {
        let field = NSTextField(labelWithString: value)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = .labelColor
        return field
    }

    // MARK: - Layout

    private func build() {
        guard let window else { return }

        let root = NSView()
        root.wantsLayer = true

        // Transparent content surface.
        root.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = root

        // MARK: Liquid Glass Sidebar

        let sidebarContent = NSView()

        let glass = NSGlassEffectView()
        glass.style = .clear

        // Square pane edges let the glass and detail surface meet at 90 degrees.
        glass.cornerRadius = 0
        glass.contentView = sidebarContent

        root.addSubview(glass)
        glass.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            // Full-height navigation pane. Its trailing edge is the clean
            // 90-degree join with the right-hand settings surface.
            glass.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            glass.topAnchor.constraint(equalTo: root.topAnchor),
            glass.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            glass.widthAnchor.constraint(equalToConstant: 220)
        ])

        // MARK: Sidebar Contents

        let brand = heading(
            "OptionTab",
            size: 19,
            weight: .bold
        )

        let caption = NSTextField(labelWithString: "PREFERENCES")
        caption.font = .systemFont(ofSize: 10, weight: .semibold)
        caption.textColor = .secondaryLabelColor

        sidebarButtons.orientation = .vertical
        sidebarButtons.alignment = .leading
        sidebarButtons.spacing = 5
        sidebarButtons.translatesAutoresizingMaskIntoConstraints = false

        let sidebarStack = NSStackView(
            views: [brand, caption, sidebarButtons]
        )

        sidebarStack.orientation = .vertical
        sidebarStack.alignment = .leading
        sidebarStack.spacing = 13
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false

        sidebarContent.addSubview(sidebarStack)

        NSLayoutConstraint.activate([
            sidebarStack.topAnchor.constraint(
                equalTo: sidebarContent.topAnchor,
                constant: 52
            ),
            sidebarStack.leadingAnchor.constraint(
                equalTo: sidebarContent.leadingAnchor,
                constant: 15
            ),
            sidebarStack.trailingAnchor.constraint(
                equalTo: sidebarContent.trailingAnchor,
                constant: -15
            )
        ])

        Page.allCases.forEach { page in
            sidebarButtons.addArrangedSubview(sidebarButton(page))
        }

        // MARK: Main Content Surface

        // The detail pane fills the remaining window and meets the glass
        // sidebar directly. Its color is resolved per appearance, so it
        // follows the Theme setting (and the system) correctly.
        let contentPanel = ThemedSurface()
        contentPanel.wantsLayer = true
        contentPanel.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(contentPanel)

        NSLayoutConstraint.activate([
            contentPanel.leadingAnchor.constraint(equalTo: glass.trailingAnchor),
            contentPanel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentPanel.topAnchor.constraint(equalTo: root.topAnchor),
            contentPanel.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        // MARK: Main Content

        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentHost.wantsLayer = true
        contentHost.layer?.backgroundColor = NSColor.clear.cgColor

        contentPanel.addSubview(contentHost)

        NSLayoutConstraint.activate([
            contentHost.leadingAnchor.constraint(
                equalTo: contentPanel.leadingAnchor,
                constant: 25
            ),
            contentHost.trailingAnchor.constraint(
                equalTo: contentPanel.trailingAnchor,
                constant: -25
            ),
            contentHost.topAnchor.constraint(
                equalTo: contentPanel.topAnchor,
                constant: 43
            ),
            contentHost.bottomAnchor.constraint(
                equalTo: contentPanel.bottomAnchor,
                constant: -22
            )
        ])

        // Header

        pageTitle.font = .systemFont(ofSize: 27, weight: .bold)
        pageTitle.textColor = .labelColor

        pageSubtitle.font = .systemFont(ofSize: 13, weight: .regular)
        pageSubtitle.textColor = .secondaryLabelColor

        let header = NSStackView(
            views: [pageTitle, pageSubtitle]
        )

        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 5
        header.translatesAutoresizingMaskIntoConstraints = false

        contentHost.addSubview(header)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: contentHost.topAnchor),
            header.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor)
        ])

        showPage(.general, animated: false)
    }

    // MARK: - Sidebar Buttons

    private func sidebarButton(_ page: Page) -> NSButton {
        let button = NSButton(
            title: page.rawValue,
            target: nil,
            action: nil
        )

        button.image = NSImage(
            systemSymbolName: page.symbol,
            accessibilityDescription: page.rawValue
        )

        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.alignment = .left
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.bezelStyle = .rounded
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor

        // Needed for the selected-row highlight to actually draw.
        button.wantsLayer = true

        button.widthAnchor.constraint(equalToConstant: 160).isActive = true
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true

        wire(button) { [weak self] _ in
            self?.showPage(page)
        }

        button.identifier = NSUserInterfaceItemIdentifier(
            "sidebar.\(page.rawValue)"
        )

        return button
    }

    private func updateSidebarSelection() {
        for case let button as NSButton in sidebarButtons.arrangedSubviews {
            let isSelected = button.identifier?.rawValue ==
                "sidebar.\(selectedPage.rawValue)"

            button.contentTintColor = isSelected
                ? .controlAccentColor
                : .secondaryLabelColor

            button.font = .systemFont(
                ofSize: 13,
                weight: isSelected ? .semibold : .medium
            )

            // Resolve the dynamic accent under the button's own appearance.
            var fill = NSColor.clear.cgColor

            if isSelected {
                button.effectiveAppearance.performAsCurrentDrawingAppearance {
                    fill = NSColor.controlAccentColor
                        .withAlphaComponent(0.13).cgColor
                }
            }

            button.layer?.backgroundColor = fill
            button.layer?.cornerRadius = 9
        }
    }

    // MARK: - Animated Navigation

    private func showPage(
        _ page: Page,
        animated: Bool = true
    ) {
        selectedPage = page
        updateSidebarSelection()

        pageTitle.stringValue = page.rawValue
        pageSubtitle.stringValue = page.subtitle

        let newView = createPage(page)
        newView.alphaValue = animated ? 0 : 1
        newView.translatesAutoresizingMaskIntoConstraints = false

        let replace = { [weak self] in
            guard let self else { return }

            self.currentPageView?.removeFromSuperview()
            self.contentHost.addSubview(newView)

            NSLayoutConstraint.activate([
                newView.topAnchor.constraint(
                    equalTo: self.pageSubtitle.bottomAnchor,
                    constant: 24
                ),
                newView.leadingAnchor.constraint(
                    equalTo: self.contentHost.leadingAnchor
                ),
                newView.trailingAnchor.constraint(
                    equalTo: self.contentHost.trailingAnchor
                ),
                newView.bottomAnchor.constraint(
                    equalTo: self.contentHost.bottomAnchor
                )
            ])

            self.currentPageView = newView
        }

        if animated, let previous = currentPageView {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(
                    name: .easeInEaseOut
                )
                previous.animator().alphaValue = 0
            } completionHandler: {
                DispatchQueue.main.async {
                    replace()

                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.28
                        context.timingFunction = CAMediaTimingFunction(
                            controlPoints: 0.2, 0.8, 0.2, 1.0
                        )
                        newView.animator().alphaValue = 1
                    }
                }
            }
        } else {
            replace()
        }
    }

    // MARK: - Page Builders

    private func createPage(_ page: Page) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 25
        stack.translatesAutoresizingMaskIntoConstraints = false

        switch page {

        case .general:
            stack.addArrangedSubview(section(
                "Activation",
                subtitle: "Choose how you invoke OptionTab.",
                rows: [
                    popup(
                        "Trigger modifier",
                        "modifier",
                        [
                            ("Option (⌥)", "option"),
                            ("Control (⌃)", "control")
                        ],
                        "option"
                    ),
                    check(
                        "Modifier + ` switches windows of the current app only",
                        "appOnly",
                        true
                    ),
                    popup(
                        "Selection starts on",
                        "startAt",
                        [
                            ("Previous window", "previous"),
                            ("Current window", "current")
                        ],
                        "previous"
                    ),
                    slider(
                        "Delay before showing",
                        "showDelay",
                        0, 500, 0, " ms"
                    )
                ]
            ))

            stack.addArrangedSubview(section(
                "System",
                subtitle: "Manage startup and system integration.",
                rows: [
                    popup(
                        "Show switcher on",
                        "screen",
                        [
                            ("Screen with the mouse", "mouse"),
                            ("Main screen", "main"),
                            ("Screen of the active window", "active")
                        ],
                        "mouse"
                    ),
                    text(
                        "Excluded apps",
                        "excluded",
                        "Names or bundle IDs"
                    ),
                    loginRow(),
                    check(
                        "Show menu bar icon",
                        "menuBar",
                        true
                    ) {
                        (NSApp.delegate as? AppDelegate)?.applyMenuBar()
                    },
                    permissionsRow()
                ]
            ))

        case .appearance:
            stack.addArrangedSubview(section(
                "Glass appearance",
                subtitle: "Customize the native Liquid Glass experience.",
                rows: [
                    popup(
                        "Glass style",
                        "glass",
                        [
                            ("Clear", "clear"),
                            ("Regular", "regular")
                        ],
                        "clear"
                    ),
                    popup(
                        "Theme",
                        "theme",
                        [
                            ("Follow system", "system"),
                            ("Light", "light"),
                            ("Dark", "dark")
                        ],
                        "system"
                    ) { [weak self] in
                        self?.applyTheme()
                    }
                ]
            ))

            stack.addArrangedSubview(section(
                "Window previews",
                subtitle: "Fine-tune the visual presentation.",
                rows: [
                    slider(
                        "Thumbnail height",
                        "thumbHeight",
                        90, 240, 140, " pt"
                    ),
                    slider(
                        "Thumbnail border",
                        "borderWidth",
                        0, 4, 1, " px"
                    ),
                    slider(
                        "Selector border width",
                        "ringWidth",
                        0, 6, 3, " px"
                    ),
                    slider(
                        "Corner radius",
                        "cornerRadius",
                        0, 16, 8, " pt"
                    )
                ]
            ))

            stack.addArrangedSubview(section(
                "Information",
                subtitle: "Choose how window names and details appear.",
                rows: [
                    popup(
                        "Window names",
                        "nameMode",
                        [
                            ("Popup above the selection", "popup"),
                            ("Inside each thumbnail", "inline")
                        ],
                        "popup"
                    ),
                    check("Show window titles", "showTitles", true),
                    check("Show app icon next to the title", "showAppIcon", true),
                    check("Show profile / instance / state badges", "showBadges", true),
                    check("Icons only (no window previews)", "iconsOnly", false)
                ]
            ))

        case .windows:
            stack.addArrangedSubview(section(
                "Window visibility",
                subtitle: "Choose which windows appear in the switcher.",
                rows: [
                    check("Show minimized windows", "showMinimized", true),
                    check("Show windows of hidden apps", "showHidden", true)
                ]
            ))

            stack.addArrangedSubview(section(
                "Live previews",
                subtitle: "Configure preview rendering.",
                rows: [
                    check("Live previews", "live", true),
                    popup(
                        "Live preview frame rate",
                        "liveFPS",
                        [
                            ("5 fps", "5"),
                            ("10 fps", "10"),
                            ("15 fps", "15"),
                            ("30 fps", "30")
                        ],
                        "15"
                    )
                ]
            ))

            stack.addArrangedSubview(section(
                "Interaction",
                subtitle: "Control thumbnail selection and shortcuts.",
                rows: [
                    check(
                        "Hovering a thumbnail focuses it (click to switch)",
                        "hoverSelect",
                        true
                    ),
                    check(
                        "While open: W closes window, M minimizes, H hides app, Q quits app",
                        "windowActions",
                        true
                    )
                ]
            ))

        case .animations:
            stack.addArrangedSubview(section(
                "Motion",
                subtitle: "Control the motion throughout OptionTab.",
                rows: [
                    popup(
                        "Animations",
                        "animations",
                        [
                            ("Full", "full"),
                            ("Reduced (fades only)", "reduced"),
                            ("Off", "off")
                        ],
                        "full"
                    ),
                    popup(
                        "Switch transition",
                        "transition",
                        [
                            ("Zoom into the window", "zoom"),
                            ("Fade", "fade"),
                            ("None", "none")
                        ],
                        "zoom"
                    )
                ]
            ))

            stack.addArrangedSubview(section(
                "Maintenance",
                subtitle: "Restore the original application preferences.",
                rows: [
                    button("Reset all settings", symbol: "arrow.counterclockwise") {
                        self.resetSettings()
                    }
                ]
            ))
        }

        // Scrollable content, with no opaque page background.

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.documentView = stack
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.widthAnchor.constraint(
                equalTo: scroll.contentView.widthAnchor,
                constant: -18
            )
        ])

        return container
    }

    // MARK: - Section Builder

    private func section(
        _ title: String,
        subtitle: String,
        rows: [NSView]
    ) -> NSView {
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 12

        let titleLabel = heading(
            title,
            size: 15,
            weight: .semibold
        )

        let description = NSTextField(labelWithString: subtitle)
        description.font = .systemFont(ofSize: 12)
        description.textColor = .secondaryLabelColor

        let header = NSStackView(
            views: [titleLabel, description]
        )

        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 3

        container.addArrangedSubview(header)

        let controls = NSStackView(views: rows)
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 11

        container.addArrangedSubview(controls)

        let separator = NSBox()
        separator.boxType = .separator

        container.addArrangedSubview(separator)

        separator.widthAnchor.constraint(
            equalTo: container.widthAnchor
        ).isActive = true

        container.widthAnchor.constraint(
            greaterThanOrEqualToConstant: 400
        ).isActive = true

        return container
    }

    // MARK: - Control Builders

    private func row(
        _ label: String,
        _ control: NSView
    ) -> NSView {
        let title = NSTextField(labelWithString: label)
        title.font = .systemFont(ofSize: 12)
        title.textColor = .secondaryLabelColor

        title.widthAnchor.constraint(equalToConstant: 145).isActive = true

        let stack = NSStackView(views: [title, control])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 12

        return stack
    }

    private func check(
        _ title: String,
        _ key: String,
        _ def: Bool,
        _ after: (() -> Void)? = nil
    ) -> NSView {
        let button = NSButton(
            checkboxWithTitle: title,
            target: nil,
            action: nil
        )

        button.state = Prefs.bool(key, def) ? .on : .off
        button.font = .systemFont(ofSize: 12)

        wire(button) {
            Prefs.set(
                ($0 as! NSButton).state == .on,
                key
            )
            after?()
        }

        return button
    }

    private func popup(
        _ label: String,
        _ key: String,
        _ options: [(String, String)],
        _ def: String,
        _ after: (() -> Void)? = nil
    ) -> NSView {
        let popup = NSPopUpButton(
            frame: .zero,
            pullsDown: false
        )

        popup.addItems(
            withTitles: options.map { $0.0 }
        )

        let current = Prefs.str(key, def)

        popup.selectItem(
            at: options.firstIndex {
                $0.1 == current
            } ?? 0
        )

        popup.widthAnchor.constraint(equalToConstant: 190).isActive = true

        wire(popup) {
            let index = ($0 as! NSPopUpButton).indexOfSelectedItem

            guard options.indices.contains(index) else {
                return
            }

            Prefs.set(options[index].1, key)
            after?()
        }

        return row(label, popup)
    }

    private func slider(
        _ label: String,
        _ key: String,
        _ low: Double,
        _ high: Double,
        _ def: Double,
        _ unit: String = ""
    ) -> NSView {
        let value = NSTextField(labelWithString: "")
        value.font = .monospacedDigitSystemFont(
            ofSize: 11,
            weight: .medium
        )
        value.textColor = .secondaryLabelColor

        value.widthAnchor.constraint(equalToConstant: 55).isActive = true

        let slider = NSSlider(
            value: Prefs.num(key, def),
            minValue: low,
            maxValue: high,
            target: nil,
            action: nil
        )

        slider.widthAnchor.constraint(equalToConstant: 170).isActive = true

        let update: (Double) -> Void = { v in
            value.stringValue = "\(Int(v))\(unit)"
        }

        update(Prefs.num(key, def))

        wire(slider) {
            let v = ($0 as! NSSlider).doubleValue.rounded()
            Prefs.set(v, key)
            update(v)
        }

        let controls = NSStackView(
            views: [slider, value]
        )

        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 8

        return row(label, controls)
    }

    private func text(
        _ label: String,
        _ key: String,
        _ placeholder: String
    ) -> NSView {
        let field = NSTextField(
            string: Prefs.str(key, "")
        )

        field.placeholderString = placeholder

        field.widthAnchor.constraint(equalToConstant: 230).isActive = true

        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true

        wire(field) {
            Prefs.set(
                ($0 as! NSTextField).stringValue,
                key
            )
        }

        return row(label, field)
    }

    private func button(
        _ title: String,
        symbol: String,
        _ action: @escaping () -> Void
    ) -> NSButton {
        let button = NSButton(
            title: title,
            target: nil,
            action: nil
        )

        button.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: nil
        )

        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: 12)

        wire(button) { _ in action() }

        return button
    }

    // MARK: - System Integrations

    private func loginRow() -> NSView {
        let button = NSButton(
            checkboxWithTitle: "Launch OptionTab at login",
            target: nil,
            action: nil
        )

        button.state = SMAppService.mainApp.status == .enabled
            ? .on : .off

        wire(button) {
            do {
                if ($0 as! NSButton).state == .on {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                NSSound.beep()

                button.state = SMAppService.mainApp.status == .enabled
                    ? .on : .off
            }
        }

        return button
    }

    private func permissionsRow() -> NSView {
        let stack = NSStackView(views: [
            button("Accessibility", symbol: "accessibility") {
                NSWorkspace.shared.open(
                    URL(string:
                        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                    )!
                )
            },
            button("Screen Recording", symbol: "record.circle") {
                NSWorkspace.shared.open(
                    URL(string:
                        "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                    )!
                )
            },
            button("Self-test", symbol: "checkmark.circle") {
                (NSApp.delegate as? AppDelegate)?.selfTest()
            }
        ])

        stack.orientation = .horizontal
        stack.spacing = 6

        return row("Permissions", stack)
    }

    // MARK: - Reset

    private func resetSettings() {
        guard let identifier = Bundle.main.bundleIdentifier else {
            return
        }

        let alert = NSAlert()
        alert.messageText = "Reset OptionTab settings?"
        alert.informativeText =
            "All preferences will return to their default values."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        UserDefaults.standard.removePersistentDomain(
            forName: identifier
        )

        window?.close()
    }
}
