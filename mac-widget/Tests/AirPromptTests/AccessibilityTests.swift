import Testing
@testable import AirPrompt

@Test @MainActor func grantedAccessKeepsLaunchQuiet() {
    let service = AccessibilityService(checkAccess: { true }, promptForAccess: {
        Issue.record("Already authorized launch requested permission")
        return false
    }, showSettings: { Issue.record("Already authorized launch opened Settings") })
    #expect(service.requestIfNeeded())
}

@Test @MainActor func removedAccessRequestsRegistrationBeforeOpeningSettings() async {
    var allowed = false
    var events: [String] = []
    let service = AccessibilityService(
        checkAccess: { allowed },
        promptForAccess: { events.append("request"); return false },
        showSettings: { events.append("settings") }
    )
    #expect(!service.requestIfNeeded())
    #expect(events == ["request", "settings"])
    // A denied paste leaves the clipboard alone and doesn't interrupt the editor.
    let result = await service.deliver(to: nil, revision: service.revision)
    #expect(result == .permissionRequired)
    #expect(events == ["request", "settings"])
    allowed = true
    #expect(service.isTrusted())
    #expect(service.requestIfNeeded())
    #expect(events == ["request", "settings"])
    allowed = false
    #expect(!service.requestIfNeeded())
    #expect(events == ["request", "settings", "request", "settings"])
}

@Test @MainActor func grantDuringCheckSkipsSettings() {
    let service = AccessibilityService(checkAccess: { false }, promptForAccess: { true },
                                       showSettings: { Issue.record("Access already granted") })
    #expect(service.requestIfNeeded())
}
