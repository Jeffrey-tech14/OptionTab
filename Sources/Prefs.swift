import Cocoa

/// All user settings (UserDefaults-backed). Read fresh every time, so changes apply the next time the switcher opens.
enum Prefs {
    private static let d = UserDefaults.standard
    static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
    static func num(_ k: String, _ def: Double) -> Double { d.object(forKey: k) == nil ? def : d.double(forKey: k) }
    static func str(_ k: String, _ def: String) -> String { d.string(forKey: k) ?? def }
    static func set(_ v: Any?, _ k: String) { d.set(v, forKey: k) }

    // Shortcuts
    static var triggerFlag: CGEventFlags { str("modifier", "option") == "control" ? .maskControl : .maskAlternate }
    static var appOnlyShortcut: Bool { bool("appOnly", true) }        // Modifier + ` = windows of the current app
    static var startAtPrevious: Bool { str("startAt", "previous") == "previous" }
    static var showDelay: Double { num("showDelay", 0) / 1000 }       // seconds
    static var screen: String { str("screen", "mouse") }              // mouse | main | active
    static var excluded: Set<String> {
        Set(str("excluded", "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }

    // Appearance
    static var theme: String { str("theme", "system") }               // system | light | dark
    static var thumbHeight: CGFloat { CGFloat(num("thumbHeight", 140)) }   // bar height follows this; widths follow each window's aspect ratio
    static var glassClear: Bool { str("glass", "regular") == "clear" }
    static var borderWidth: CGFloat { CGFloat(num("borderWidth", 1)) }
    static var ringWidth: CGFloat { CGFloat(num("ringWidth", 3)) }
    static var cornerRadius: CGFloat { CGFloat(num("cornerRadius", 8)) }
    static var showTitles: Bool { bool("showTitles", true) }
    static var showAppIcon: Bool { bool("showAppIcon", true) }
    static var showBadges: Bool { bool("showBadges", true) }
    static var iconsOnly: Bool { bool("iconsOnly", false) }

    // Windows & previews
    static var showMinimized: Bool { bool("showMinimized", true) }
    static var showHidden: Bool { bool("showHidden", true) }
    static var live: Bool { bool("live", true) }
    static var liveFPS: Int { Int(num("liveFPS", 15)) }
    static var hoverSelect: Bool { bool("hoverSelect", true) }
    static var windowActions: Bool { bool("windowActions", true) }     // W close, M minimize, H hide app, Q quit app

    // Animation
    static var animations: String { str("animations", "full") }       // full | reduced | off
    static var transition: String {                                    // zoom | fade | none
        if let t = d.string(forKey: "transition") { return t }
        return bool("zoom", true) ? "zoom" : "none"
    }
}

/// 0 = no animation, 1 = fades only, 2 = full (springs, stagger, zoom)
func motionLevel() -> Int {
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return 0 }
    switch Prefs.animations { case "off": return 0; case "reduced": return 1; default: return 2 }
}

/// Effective switch transition after the animation level is applied (reduced motion = fades only).
func transitionStyle() -> String {
    let m = motionLevel()
    if m == 0 { return "none" }
    let t = Prefs.transition
    return (t == "zoom" && m < 2) ? "fade" : t
}
