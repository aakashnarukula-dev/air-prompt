import ApplicationServices
import AppKit

@MainActor
final class AccessibilityService: TranscriptOutput {
    static let shared = AccessibilityService()

    private let directTextRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        "AXSearchField",
        kAXComboBoxRole as String
    ]
    private let editableAttribute = "AXEditable"
    private let webAreaRole = "AXWebArea"

    private let checkAccess: () -> Bool
    private let promptForAccess: () -> Bool
    private let showSettings: () -> Void

    init(checkAccess: @escaping () -> Bool = { AXIsProcessTrusted() },
         promptForAccess: @escaping () -> Bool = {
             let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
             return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
         },
         showSettings: @escaping () -> Void = {
             if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                 NSWorkspace.shared.open(url)
             }
         }) {
        self.checkAccess = checkAccess
        self.promptForAccess = promptForAccess
        self.showSettings = showSettings
    }

    func isTrusted() -> Bool { checkAccess() }

    // macOS owns registration and consent. A previous denial can suppress
    // the system prompt, so also show the pane for the user's manual switch.
    @discardableResult
    func requestIfNeeded() -> Bool {
        if isTrusted() || promptForAccess() { return true }
        showSettings()
        return false
    }

    func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    var revision: Int { NSPasteboard.general.changeCount }

    func deliver(to app: NSRunningApplication?, revision expected: Int) async -> PasteResult {
        guard revision == expected, !Task.isCancelled else { return .changed }
        // Recheck live so enabling access takes effect without restarting.
        // Never bring Settings in front of the user's editor during a paste.
        guard isTrusted() else { return .permissionRequired }
        guard let app, !app.isTerminated else { return .failed }
        // Clicking the floating control can briefly make Air Prompt frontmost.
        // Restore the editor only in that case. Never steal focus from another app.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            app.activate(options: [.activateAllWindows])
        }
        for _ in 0..<12 {
            if app.isActive { break }
            try? await Task.sleep(for: .milliseconds(25))
            if Task.isCancelled { return .changed }
        }
        guard app.isActive, revision == expected, !Task.isCancelled else { return .changed }
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        else { return .failed }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return .sent
    }

    func focusedTextInput() -> Bool {
        let app = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return false }
        let axElement = unsafeDowncast(element, to: AXUIElement.self)
        return isEditableTextElement(axElement)
    }

    private func isEditableTextElement(_ element: AXUIElement) -> Bool {
        let role = stringAttribute(kAXRoleAttribute as String, on: element)
        if let role, directTextRoles.contains(role) {
            return true
        }

        if boolAttribute(editableAttribute, on: element) == true {
            return true
        }

        // Many modern apps expose custom editors via a generic role while still
        // surfacing that the focused element accepts a mutable value/selection.
        if isAttributeSettable(kAXValueAttribute as String, on: element) {
            return true
        }

        if isAttributeSettable(kAXSelectedTextRangeAttribute as String, on: element) {
            return true
        }

        return role == webAreaRole && boolAttribute(kAXFocusedAttribute as String, on: element) == true
    }

    private func stringAttribute(_ name: String, on element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func boolAttribute(_ name: String, on element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        if let boolValue = value as? Bool {
            return boolValue
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        return nil
    }

    private func isAttributeSettable(_ name: String, on element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(element, name as CFString, &settable)
        return result == .success && settable.boolValue
    }
}
