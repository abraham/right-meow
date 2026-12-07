import Domain
import Foundation
import Testing

@Suite("Domain primitives (WorkspaceScope, ActionState, main-thread guard)")
struct DomainPrimitivesTests {
    @Test("WorkspaceScope matches repository owners case-insensitively")
    func workspaceScopeMatching() {
        let personal = WorkspaceScope.personal(ownerLogin: "Abraham")
        #expect(personal.matches(repoOwner: "abraham"))
        #expect(personal.matches(repoOwner: "ABRAHAM"))
        #expect(!personal.matches(repoOwner: "acme-org"))

        let org = WorkspaceScope.organization(login: "acme-org")
        #expect(org.matches(repoOwner: "ACME-ORG"))
        #expect(!org.matches(repoOwner: "abraham"))
    }

    @Test("ActionState pins focus whenever non-idle")
    func actionStateFocusPin() {
        #expect(!ActionState.idle.isFocusPinned)
        #expect(ActionState.submitting(label: "Approving...").isFocusPinned)
        #expect(
            ActionState.failed(
                ActionErrorDisplay(message: "HTTP 422"),
                preservedDraft: "Keep my review text"
            ).isFocusPinned
        )
    }

    private static func verifyOffMainSynchronously() -> Bool {
        assertNotMainThread()
        return !Thread.isMainThread
    }

    @Test("assertNotMainThread passes on background task")
    func offMainGuardPassesOffMain() async {
        let ranOffMain = await Task.detached {
            Self.verifyOffMainSynchronously()
        }.value
        #expect(ranOffMain)
    }
}
