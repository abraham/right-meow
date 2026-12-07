import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage

enum AuthSteps {
    static func register(into registry: StepRegistry) {
        registry.register(#"the current time is "([^"]+)""#) { world, match in
            try world.clock.setISO8601(match[0])
        }

        registry.register(#"(\d+) minutes elapse"#) { world, match in
            let minutes = Double(match[0])!
            world.clock.advance(by: minutes * 60)
        }

        registry.register(#"I am signed in as "([^"]+)""#) { world, match in
            let login = match[0]
            try await world.tokenStore.saveSession(
                AuthSession(
                    accessToken: "cucumber-session-token",
                    user: AuthenticatedUser(login: login, displayName: login.capitalized),
                    scopes: ["repo", "notifications", "read:org"],
                    createdAt: world.clock.now()
                )
            )
            await world.container.start()
            await world.container.waitForWorkspaceSync()
        }

        registry.register(
            #"GitHub Device Flow will return code "([^"]+)" and authorize "([^"]+)" after pending and slow_down"#
        ) { world, match in
            let code = match[0]
            let login = match[1]
            let deviceJSON = """
                {"device_code":"dev-code-1","user_code":"\(code)","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}
                """
            await world.transport.enqueueRoute(
                method: "POST",
                pathSuffix: "/login/device/code",
                responses: [HTTPResponse(statusCode: 200, body: Data(deviceJSON.utf8))]
            )
            await world.transport.enqueueRoute(
                method: "POST",
                pathSuffix: "/login/oauth/access_token",
                responses: [
                    HTTPResponse(statusCode: 200, body: Data(#"{"error":"authorization_pending"}"#.utf8)),
                    HTTPResponse(statusCode: 200, body: Data(#"{"error":"slow_down"}"#.utf8)),
                    HTTPResponse(
                        statusCode: 200,
                        body: Data(
                            #"{"access_token":"cucumber-oauth-token","token_type":"bearer","scope":"repo,notifications,read:org"}"#
                                .utf8)),
                ]
            )
            await world.transport.overrideRoute(
                method: "GET",
                pathSuffix: "/user",
                response: HTTPResponse(
                    statusCode: 200,
                    headers: ["X-OAuth-Scopes": "repo, notifications, read:org"],
                    body: Data(#"{"login":"\#(login)","name":"\#(login.capitalized)"}"#.utf8)
                )
            )
            await world.container.start()
        }

        registry.register(#""([^"]+)" belongs to organization "([^"]+)""#) { world, match in
            let org = match[1]
            await world.transport.overrideRoute(
                method: "GET",
                pathSuffix: "/user/orgs",
                response: HTTPResponse(statusCode: 200, body: Data(#"[{"login":"\#(org)"}]"#.utf8))
            )
        }

        registry.register(#"I start GitHub Device Flow sign-in"#) { world, _ in
            await world.container.handle(.startDeviceSignIn)
            await world.container.waitForAuthPolling()
            await world.container.waitForWorkspaceSync()
        }

        registry.register(#"a mid-session 401 unauthorized error occurs"#) { world, _ in
            await world.container.handleUnauthorized(reason: .tokenExpiredOrRevoked)
        }

        registry.register(#"I sign out"#) { world, _ in
            await world.container.handle(.signOut)
        }

        registry.register(#"the auth state should be signed in as "([^"]+)""#) { world, match in
            let expected = match[0]
            let snap = await world.container.snapshot()
            guard case .signedIn(let user) = snap.auth, user.login == expected else {
                throw StepError.assertionFailed("Expected signedIn(\(expected)), got \(snap.auth)")
            }
        }

        registry.register(#"the available workspaces should include "([^"]+)" and "([^"]+)""#) { world, match in
            let titles = await world.container.snapshot().workspace.workspaces.map(\.scope.displayTitle)
            guard titles.contains(match[0]) && titles.contains(match[1]) else {
                throw StepError.assertionFailed(
                    "Expected workspaces containing \(match[0]) and \(match[1]), got \(titles)")
            }
        }

        registry.register(#"the auth state should require re-authentication for "([^"]+)""#) { world, match in
            let expected = match[0]
            let snap = await world.container.snapshot()
            guard case .reauthenticationRequired(let user, _) = snap.auth, user.login == expected else {
                throw StepError.assertionFailed("Expected reauthenticationRequired(\(expected)), got \(snap.auth)")
            }
        }

        registry.register(#"the auth state should be signed out"#) { world, _ in
            let snap = await world.container.snapshot()
            guard snap.auth == .signedOut else {
                throw StepError.assertionFailed("Expected signedOut, got \(snap.auth)")
            }
        }

        registry.register(#""([^"]+)" should still have (\d+) active snoozed task"#) { world, match in
            let scope = resolveScope(match[0], currentLogin: "abraham")
            let expected = Int(match[1])!
            let snoozes = try await world.userDB.activeSnoozes(scope: scope, now: world.clock.now())
            guard snoozes.count == expected else {
                throw StepError.assertionFailed("Expected \(expected) active snoozes, got \(snoozes.count)")
            }
        }

        registry.register(#"local cache for "([^"]+)" should be empty"#) { world, match in
            let scope = resolveScope(match[0], currentLogin: "abraham")
            let snap = try await world.cacheDB.loadWorkspaceSnapshot(scope: scope)
            guard snap.items.isEmpty else {
                throw StepError.assertionFailed("Expected empty local cache, got \(snap.items.count) items")
            }
        }
    }

    static func resolveScope(_ label: String, currentLogin: String) -> WorkspaceScope {
        if label.caseInsensitiveCompare("Personal") == .orderedSame {
            return .personal(ownerLogin: currentLogin)
        }
        return .organization(login: label)
    }

    static func defaultRepo(for scopeLabel: String) -> (owner: String, repo: String) {
        if scopeLabel.caseInsensitiveCompare("Personal") == .orderedSame {
            return ("abraham", "right-meow")
        }
        return (scopeLabel, "api")
    }
}
