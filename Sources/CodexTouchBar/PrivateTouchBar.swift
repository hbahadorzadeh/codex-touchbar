import AppKit
import Darwin

/// Private, personal-use-only Touch Bar bridge.
/// No public AppKit API can add a persistent Control Strip item.
enum PrivateTouchBar {
    static let identifier = NSTouchBarItem.Identifier("com.hbahadorzadeh.codex-touchbar.control-strip")
    private static var frameworkHandle: UnsafeMutableRawPointer?
    private typealias PresenceFunction = @convention(c) (CFString, Bool) -> Void
    private static var closeBoxFunction: (@convention(c) (Bool) -> Void)?

    static func install(item: NSTouchBarItem) -> Bool {
        guard let setPresence = setPresenceFunction() else {
            DebugLog.write("private Touch Bar: DFRFoundation unavailable")
            return false
        }
        let addSelector = Selector(("addSystemTrayItem:"))
        let trayClass = NSTouchBarItem.self as AnyObject
        guard trayClass.responds(to: addSelector) else {
            DebugLog.write("private Touch Bar: NSTouchBarItem.addSystemTrayItem: unavailable")
            return false
        }
        _ = trayClass.perform(addSelector, with: item)
        setPresence(identifier.rawValue as CFString, true)
        closeBoxFunction?(true)
        DebugLog.write("private Touch Bar: Control Strip item installed")
        return true
    }

    static func present(touchBar: NSTouchBar) -> Bool {
        let touchBarClass = NSTouchBar.self as AnyObject
        let modern = Selector(("presentSystemModalTouchBar:systemTrayItemIdentifier:"))
        let legacy = Selector(("presentSystemModalFunctionBar:systemTrayItemIdentifier:"))
        if touchBarClass.responds(to: modern) {
            _ = touchBarClass.perform(modern, with: touchBar, with: identifier.rawValue)
            DebugLog.write("private Touch Bar: presented using system modal Touch Bar selector")
            return true
        }
        if touchBarClass.responds(to: legacy) {
            _ = touchBarClass.perform(legacy, with: touchBar, with: identifier.rawValue)
            DebugLog.write("private Touch Bar: presented using legacy system modal function bar selector")
            return true
        }
        DebugLog.write("private Touch Bar: modal presentation selector unavailable")
        return false
    }

    private static func setPresenceFunction() -> PresenceFunction? {
        let path = "/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation"
        if frameworkHandle == nil { frameworkHandle = dlopen(path, RTLD_LAZY) }
        guard let frameworkHandle,
              let symbol = dlsym(frameworkHandle, "DFRElementSetControlStripPresenceForIdentifier") else { return nil }
        if closeBoxFunction == nil, let closeSymbol = dlsym(frameworkHandle, "DFRSystemModalShowsCloseBoxWhenFrontMost") {
            closeBoxFunction = unsafeBitCast(closeSymbol, to: (@convention(c) (Bool) -> Void).self)
        }
        return unsafeBitCast(symbol, to: PresenceFunction.self)
    }
}
