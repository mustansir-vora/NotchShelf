import AppKit
import ApplicationServices

/// Works out whether the app in front would take a paste where its cursor is, so picking a
/// clipboard item can paste it there as well as copy it.
enum PasteTarget {
    /// Roles of the elements that hold typed text.
    static let textRoles: Set<String> = [kAXTextFieldRole as String, kAXTextAreaRole as String,
                                         kAXComboBoxRole as String, "AXSearchField"]

    /// Whether ⌘V would land somewhere in `app`: its focused element is a field or editor that
    /// takes text, or, when that can't be told, its own Edit › Paste item is enabled.
    @MainActor static func canPaste(in app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> Bool {
        guard AXIsProcessTrusted(), let app, app.processIdentifier != getpid() else { return false }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        if let focused = element(appElement, kAXFocusedUIElementAttribute as String), takesText(focused) {
            return true
        }
        return pasteMenuEnabled(appElement) ?? false
    }

    /// A text field, text view or web text box that can be edited.
    static func takesText(_ element: AXUIElement) -> Bool {
        let role = string(element, kAXRoleAttribute as String) ?? ""
        if textRoles.contains(role) {
            // Read-only text views share the role; editable ones let their text or selection be set.
            return settable(element, kAXValueAttribute as String) || settable(element, kAXSelectedTextRangeAttribute as String)
        }
        // Inside an editable web area (a contenteditable box in Safari or Chrome).
        return value(element, "AXEditableAncestor") != nil
    }

    /// The app's Paste menu item (the one with ⌘V) and whether it's enabled; nil when the app
    /// has no such item or won't say.
    static func pasteMenuEnabled(_ appElement: AXUIElement) -> Bool? {
        guard let bar = element(appElement, kAXMenuBarAttribute as String) else { return nil }
        for top in children(bar) {
            for menu in children(top) {
                for item in children(menu) {
                    guard string(item, kAXMenuItemCmdCharAttribute as String)?.uppercased() == "V",
                          (value(item, kAXMenuItemCmdModifiersAttribute as String) as? Int) == 0 else { continue }
                    return (value(item, kAXEnabledAttribute as String) as? Bool) ?? false
                }
            }
        }
        return nil
    }

    // MARK: AX helpers

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let result = value(element, attribute), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        guard let list = value(element, kAXChildrenAttribute as String) as? [AnyObject] else { return [] }
        return list.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }

    private static func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }
}
