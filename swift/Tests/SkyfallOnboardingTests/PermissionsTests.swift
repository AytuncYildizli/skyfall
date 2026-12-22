import Foundation
import Testing
@testable import SkyfallOnboarding

@MainActor
@Suite struct PermissionsTests {
    private final class Calls: @unchecked Sendable {
        var prompts = 0
        var panes: [String] = []
    }

    private func make(dialog: Bool) -> (Permissions, Calls) {
        let (permissions, calls) = (Permissions(), Calls())
        permissions.dialogPollInterval = .milliseconds(1)
        permissions.isAccessibilityTrusted = { false }
        permissions.promptForAccessibility = { calls.prompts += 1 }
        permissions.isAccessibilityDialogVisible = { dialog }
        permissions.openPane = { calls.panes.append($0) }
        return (permissions, calls)
    }

    @Test func opensThePaneWhenNoDialogComesUp() async {
        let (permissions, calls) = make(dialog: false)
        await permissions.requestAccessibility()
        #expect(calls.prompts == 1)
        #expect(calls.panes.count == 1)
        #expect(calls.panes.first?.hasSuffix("?Privacy_Accessibility") == true)
    }

    @Test func leavesTheDialogUncoveredThenOpensThePaneOnASecondClick() async {
        let (permissions, calls) = make(dialog: true)
        await permissions.requestAccessibility()
        #expect(calls.panes.isEmpty)
        await permissions.requestAccessibility()
        #expect(calls.prompts == 1)
        #expect(calls.panes.count == 1)
    }

    @Test func theStepsMatchThePaneOfEachMacOS() {
        #expect(Permissions.accessibilitySteps(isSplit: true).contains("System & App Protection Override"))
        #expect(!Permissions.accessibilitySteps(isSplit: true).contains("Turn on"))
        #expect(Permissions.accessibilitySteps(isSplit: false).contains("Device Control and Data Access"))
    }
}
