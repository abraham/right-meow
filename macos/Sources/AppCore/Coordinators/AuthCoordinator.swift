package import Domain
package import Foundation
package import GitHubAPI
package import Storage

package struct AuthOutcome: Equatable, Sendable {
    package let state: AuthState
    package let workspaces: [WorkspaceSummary]
    package let didSwitchAccount: Bool

    package init(state: AuthState, workspaces: [WorkspaceSummary] = [], didSwitchAccount: Bool = false) {
        self.state = state
        self.workspaces = workspaces
        self.didSwitchAccount = didSwitchAccount
    }
}

/// Local data that must be removed for privacy (cached GitHub data, the Keychain token) couldn't be removed.
package struct LocalDataRemovalError: LocalizedError, Equatable, Sendable {
    package let message: String

    package init(_ message: String) {
        self.message = message
    }

    package var errorDescription: String? { message }
}

/// A user-supplied token couldn't be used to sign in; `message` is shown on the sign-in screen.
package struct TokenSignInError: LocalizedError, Equatable, Sendable {
    package let message: String

    package init(_ message: String) {
        self.message = message
    }

    package var errorDescription: String? { message }
}

/// Manages GitHub OAuth Device Flow, Keychain session bootstrap, non-destructive `401` recovery,
/// and strict cache purging on account switch or sign-out.
package actor AuthCoordinator {
    package typealias SleepFunction = @Sendable (TimeInterval) async throws -> Void
    package typealias NowFunction = @Sendable () -> Date
    package typealias Observer = @Sendable (AuthOutcome) async -> Void

    package static let requestedScopes: [(scope: String, description: String)] = [
        ("repo", "Read/act on issues, PRs, reviews & Copilot"),
        ("notifications", "Read and mark notifications as read"),
        ("read:org", "List organizations for the workspace switcher"),
        ("read:project", "Read project board columns to rank Backlog items lower"),
    ]

    private let authClient: any GitHubAuthProviding
    private let tokenStore: any TokenStore
    private let cacheStore: any GitHubCacheStore
    private let validatorStore: any HTTPValidatorStore
    private let blobStore: any ArtifactBlobStore
    private let activityLogStore: any ActivityLogStore
    private let urlOpener: any URLOpening
    private let clipboardCopier: any ClipboardCopying
    private let sleep: SleepFunction
    private let now: NowFunction
    private var observer: Observer
    private var onBeforeSessionInvalidation: @Sendable () async -> Void = {}

    private var state: AuthState = .unknown
    private var currentWorkspaces: [WorkspaceSummary] = []
    private var reauthReturnState: AuthState?
    private var pollingTask: Task<Void, Never>?

    package init(
        authClient: any GitHubAuthProviding,
        tokenStore: any TokenStore,
        cacheStore: any GitHubCacheStore,
        validatorStore: any HTTPValidatorStore,
        blobStore: any ArtifactBlobStore,
        activityLogStore: any ActivityLogStore,
        urlOpener: any URLOpening,
        clipboardCopier: any ClipboardCopying,
        sleep: @escaping SleepFunction = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
        now: @escaping NowFunction = Date.init,
        observer: @escaping Observer = { _ in }
    ) {
        self.authClient = authClient
        self.tokenStore = tokenStore
        self.cacheStore = cacheStore
        self.validatorStore = validatorStore
        self.blobStore = blobStore
        self.activityLogStore = activityLogStore
        self.urlOpener = urlOpener
        self.clipboardCopier = clipboardCopier
        self.sleep = sleep
        self.now = now
        self.observer = observer
    }

    package func setObserver(_ observer: @escaping Observer) {
        self.observer = observer
    }

    /// Registers a hook executed right before the stored OAuth session is cleared (sign-out) or overwritten
    /// by a different account (account switch), while the retiring account's token is still valid in `tokenStore`.
    package func setBeforeSessionInvalidationHandler(_ handler: @escaping @Sendable () async -> Void) {
        self.onBeforeSessionInvalidation = handler
    }

    package func currentState() -> AuthState {
        assertNotMainThread()
        return state
    }

    package func bootstrap() async -> AuthOutcome {
        assertNotMainThread()
        do {
            if let session = try await tokenStore.loadSession() {
                let cached = (try? await cacheStore.loadWorkspaces()) ?? []
                let personal = WorkspaceSummary(
                    scope: .personal(ownerLogin: session.user.login), displayName: session.user.displayName)
                let workspaces = cached.isEmpty ? [personal] : cached
                state = .signedIn(session.user)
                currentWorkspaces = workspaces
                let outcome = AuthOutcome(state: state, workspaces: workspaces)
                await observer(outcome)
                return outcome
            }
        } catch {
            await activityLogStore.append(
                ActivityEntry(
                    timestamp: now(),
                    category: .auth,
                    summary: "Failed to load Keychain session; sign-in required",
                    endpointOrAction: "Keychain.loadSession",
                    outcome: .warning,
                    redactedDetails: error.localizedDescription
                )
            )
        }
        state = .signedOut
        currentWorkspaces = []
        let outcome = AuthOutcome(state: .signedOut)
        await observer(outcome)
        return outcome
    }

    /// Validates the stored token in the background; transitions non-destructively on `401` / SSO.
    package func validateStoredSession() async {
        assertNotMainThread()
        guard let session = try? await tokenStore.loadSession() else { return }
        do {
            let userResult = try await authClient.fetchAuthenticatedUser(token: session.accessToken)
            let fetchedOrgs: [WorkspaceSummary]?
            do {
                fetchedOrgs = try await authClient.fetchOrganizations(token: session.accessToken)
            } catch let error as GitHubAPIError {
                switch error {
                case .unauthorized:
                    await handleUnauthorized(reason: .tokenExpiredOrRevoked)
                    return
                case .ssoRequired(let org, _):
                    await handleUnauthorized(reason: .ssoRequired(organization: org))
                    return
                default:
                    fetchedOrgs = nil
                }
            } catch {
                fetchedOrgs = nil
            }

            let workspaces = await resolveValidatedWorkspaces(
                user: userResult.user,
                fetchedOrganizations: fetchedOrgs
            )
            let updatedSession = AuthSession(
                accessToken: session.accessToken,
                user: userResult.user,
                scopes: userResult.grantedScopes.isEmpty ? session.scopes : userResult.grantedScopes,
                createdAt: session.createdAt
            )
            try? await tokenStore.saveSession(updatedSession)
            state = .signedIn(userResult.user)
            currentWorkspaces = workspaces
            await observer(AuthOutcome(state: state, workspaces: workspaces))
        } catch let error as GitHubAPIError {
            switch error {
            case .unauthorized:
                await handleUnauthorized(reason: .tokenExpiredOrRevoked)
            case .ssoRequired(let org, _):
                await handleUnauthorized(reason: .ssoRequired(organization: org))
            default:
                break
            }
        } catch {
            // Network/offline error during background validation leaves cached session usable.
        }
    }

    package func startDeviceSignIn(scopes: [String] = GitHubAuthClient.defaultRequestedScopes) async {
        assertNotMainThread()
        pollingTask?.cancel()
        pollingTask = nil

        if case .reauthenticationRequired = state {
            reauthReturnState = state
        } else {
            reauthReturnState = nil
        }

        do {
            let challenge = try await authClient.requestDeviceCode(scopes: scopes)
            state = .verifyingDevice(challenge, pollStatus: .waiting)
            await observer(AuthOutcome(state: state, workspaces: currentWorkspaces))

            await activityLogStore.append(
                ActivityEntry(
                    timestamp: now(),
                    category: .auth,
                    summary: "Started GitHub OAuth Device Flow",
                    endpointOrAction: "POST /login/device/code",
                    outcome: .ok
                )
            )

            pollingTask = Task { [weak self] in
                await self?.runDevicePollingLoop(challenge: challenge)
            }
        } catch {
            await activityLogStore.append(
                ActivityEntry(
                    timestamp: now(),
                    category: .auth,
                    summary: "Failed to start GitHub sign-in",
                    endpointOrAction: "POST /login/device/code",
                    outcome: .error,
                    redactedDetails: error.localizedDescription
                )
            )
            let fallbackChallenge = DeviceCodeChallenge(
                deviceCode: "",
                userCode: "—",
                verificationURI: URL(string: "https://github.com/login/device")!,
                expiresAt: now(),
                pollIntervalSeconds: 5
            )
            state = .verifyingDevice(fallbackChallenge, pollStatus: .failed(error.localizedDescription))
            await observer(AuthOutcome(state: state, workspaces: currentWorkspaces))
        }
    }

    /// Signs in with a user-supplied token (e.g. `gh auth token` or a classic personal access token) instead of
    /// Device Flow. The token is verified with `GET /user` before it is saved; missing scopes are logged as a warning.
    package func signInWithToken(_ rawToken: String) async throws(TokenSignInError) {
        assertNotMainThread()
        switch state {
        case .signedOut, .reauthenticationRequired:
            break
        default:
            return
        }
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw TokenSignInError("Paste a GitHub token to sign in.")
        }

        pollingTask?.cancel()
        pollingTask = nil
        if case .reauthenticationRequired = state {
            reauthReturnState = state
        }

        let session: AuthSession
        do {
            session = try await finalizeSignIn(accessToken: token, tokenScopes: [])
        } catch {
            reauthReturnState = nil
            throw TokenSignInError(Self.tokenSignInMessage(for: error))
        }

        let missingScopes = Self.missingRequestedScopes(granted: session.scopes)
        if !missingScopes.isEmpty {
            await activityLogStore.append(
                ActivityEntry(
                    timestamp: now(),
                    category: .auth,
                    summary: "Token is missing scopes: \(missingScopes.joined(separator: ", "))",
                    endpointOrAction: "GET /user",
                    outcome: .warning,
                    redactedDetails:
                        "Some features may be unavailable. Fine-grained tokens can't read notifications; use a classic token or `gh auth token`."
                )
            )
        }
    }

    /// Requested scopes not covered by `granted`, accounting for broader scopes that imply them.
    package static func missingRequestedScopes(granted: [String]) -> [String] {
        let grantedSet = Set(granted)
        let impliedBy: [String: Set<String>] = [
            "read:org": ["write:org", "admin:org"],
            "read:project": ["project"],
        ]
        return GitHubAuthClient.defaultRequestedScopes.filter { scope in
            !grantedSet.contains(scope) && grantedSet.isDisjoint(with: impliedBy[scope] ?? [])
        }
    }

    private static func tokenSignInMessage(for error: any Error) -> String {
        switch error {
        case let error as LocalDataRemovalError:
            return error.message
        case GitHubAPIError.unauthorized:
            return "GitHub rejected this token. Check that it was copied completely and hasn't expired or been revoked."
        default:
            return "Couldn't verify the token with GitHub. \(error.localizedDescription)"
        }
    }

    /// Awaits completion of any in-flight device polling loop (primarily useful in deterministic tests).
    package func waitForPollingCompletion() async {
        await pollingTask?.value
    }

    package func cancelSignIn() async {
        assertNotMainThread()
        pollingTask?.cancel()
        pollingTask = nil
        state = reauthReturnState ?? .signedOut
        reauthReturnState = nil
        await observer(AuthOutcome(state: state, workspaces: currentWorkspaces))
    }

    package func copyVerificationCode() async {
        assertNotMainThread()
        guard case .verifyingDevice(let challenge, _) = state else { return }
        await clipboardCopier.copyString(challenge.userCode)
    }

    /// Copies the code (design.md Screen 2), then opens the verification page. Throws when the browser can't open it.
    package func openVerificationPage() async throws {
        assertNotMainThread()
        guard case .verifyingDevice(let challenge, _) = state else { return }
        await clipboardCopier.copyString(challenge.userCode)
        try await urlOpener.openExternalURL(challenge.verificationURI)
    }

    /// Non-destructive mid-session `401` / SSO recovery: preserves snoozes, preferences, and drafts.
    package func handleUnauthorized(reason: AuthFailureReason) async {
        assertNotMainThread()
        pollingTask?.cancel()
        pollingTask = nil

        let previousUser: AuthenticatedUser? =
            switch state {
            case .signedIn(let user):
                user
            case .reauthenticationRequired(let user, _):
                user
            default:
                (try? await tokenStore.loadSession())?.user
            }

        await activityLogStore.append(
            ActivityEntry(
                timestamp: now(),
                category: .auth,
                summary: "GitHub authorization expired; re-authentication required",
                endpointOrAction: "AuthCoordinator.handleUnauthorized",
                httpStatus: 401,
                outcome: .warning
            )
        )

        if let previousUser {
            state = .reauthenticationRequired(previousUser: previousUser, reason: reason)
        } else {
            state = .signedOut
        }
        await observer(AuthOutcome(state: state, workspaces: currentWorkspaces))
    }

    /// Explicit sign-out: purges all cached GitHub data, validators, and blobs, then clears the Keychain token.
    /// Throws, leaving the user signed in, if either step fails, so a sign-out is never reported when data remains.
    package func signOut() async throws(LocalDataRemovalError) {
        assertNotMainThread()
        pollingTask?.cancel()
        pollingTask = nil
        reauthReturnState = nil

        do {
            try await purgeAllGitHubCaches()
        } catch {
            throw LocalDataRemovalError(
                "Couldn't clear cached GitHub data, so you're still signed in. Try signing out again. (\(error.localizedDescription))"
            )
        }
        // Clean up remote resources (e.g. owned Event Streams subscriptions) before removing the OAuth token.
        await onBeforeSessionInvalidation()
        do {
            try await tokenStore.clearSession()
        } catch {
            throw LocalDataRemovalError(
                "Couldn't remove your GitHub token from the Keychain, so you're still signed in. Try signing out again. (\(error.localizedDescription))"
            )
        }

        await activityLogStore.append(
            ActivityEntry(
                timestamp: now(),
                category: .auth,
                summary: "Signed out and cleared local GitHub cache",
                endpointOrAction: "AuthCoordinator.signOut",
                outcome: .ok
            )
        )

        state = .signedOut
        currentWorkspaces = []
        await observer(AuthOutcome(state: .signedOut, workspaces: []))
    }

    // MARK: - Polling & Account Switch Hygiene

    private func runDevicePollingLoop(challenge: DeviceCodeChallenge) async {
        var interval = max(challenge.pollIntervalSeconds, 1)

        while !Task.isCancelled {
            if now() >= challenge.expiresAt {
                state = .verifyingDevice(challenge, pollStatus: .expired)
                await observer(AuthOutcome(state: state, workspaces: currentWorkspaces))
                return
            }

            do {
                try await sleep(interval)
            } catch {
                return  // Cancelled
            }

            if Task.isCancelled { return }

            let result: DeviceTokenPollResult
            do {
                result = try await authClient.pollDeviceTokenOnce(deviceCode: challenge.deviceCode)
            } catch is CancellationError {
                return
            } catch {
                if Self.isTransientDevicePollError(error) {
                    if let apiError = error as? GitHubAPIError,
                        case .rateLimited(_, let resetAt, _) = apiError,
                        let resetAt
                    {
                        interval = min(max(resetAt.timeIntervalSince(now()), interval), 60)
                    }
                    continue
                }
                state = .verifyingDevice(challenge, pollStatus: .failed(error.localizedDescription))
                await observer(AuthOutcome(state: state, workspaces: currentWorkspaces))
                return
            }

            switch result {
            case .authorizationPending:
                continue
            case .slowDown(let extra):
                interval += extra
                continue
            case .expiredToken:
                state = .verifyingDevice(challenge, pollStatus: .expired)
                await observer(AuthOutcome(state: state, workspaces: currentWorkspaces))
                return
            case .accessDenied:
                state = .verifyingDevice(challenge, pollStatus: .denied)
                await observer(AuthOutcome(state: state, workspaces: currentWorkspaces))
                return
            case .authorized(let accessToken, let tokenScopes):
                do {
                    try await finalizeSignIn(accessToken: accessToken, tokenScopes: tokenScopes)
                } catch is CancellationError {
                    return
                } catch {
                    state = .verifyingDevice(challenge, pollStatus: .failed(error.localizedDescription))
                    await observer(AuthOutcome(state: state, workspaces: currentWorkspaces))
                }
                return
            }
        }
    }

    private static func isTransientDevicePollError(_ error: any Error) -> Bool {
        if let apiError = error as? GitHubAPIError {
            switch apiError {
            case .network, .rateLimited:
                return true
            case .serverError(let statusCode, _):
                return statusCode >= 500
            default:
                return false
            }
        }
        return error is URLError
    }

    /// Merges newly fetched organizations with cached SSO status, or preserves cached organizations untouched
    /// when `/user/orgs` fails transiently so startup validation never wipes the user's org switcher.
    private func resolveValidatedWorkspaces(
        user: AuthenticatedUser,
        fetchedOrganizations: [WorkspaceSummary]?
    ) async -> [WorkspaceSummary] {
        let cached = (try? await cacheStore.loadWorkspaces()) ?? currentWorkspaces
        if let fetchedOrganizations {
            let existingByScope = Dictionary(uniqueKeysWithValues: cached.map { ($0.scope, $0) })
            let mergedOrgs = fetchedOrganizations.map { org -> WorkspaceSummary in
                guard let existing = existingByScope[org.scope] else { return org }
                return WorkspaceSummary(
                    scope: org.scope,
                    displayName: org.displayName,
                    queuedCount: existing.queuedCount,
                    ssoStatus: existing.ssoStatus
                )
            }
            let workspaces = Self.buildWorkspaces(user: user, organizations: mergedOrgs)
            try? await cacheStore.saveWorkspaces(workspaces, syncedAt: now())
            return workspaces
        }

        let existingOrgs = cached.filter {
            if case .organization = $0.scope { return true }
            return false
        }
        return Self.buildWorkspaces(user: user, organizations: existingOrgs)
    }

    @discardableResult
    private func finalizeSignIn(accessToken: String, tokenScopes: [String]) async throws -> AuthSession {
        let userResult = try await authClient.fetchAuthenticatedUser(token: accessToken)
        let fetchedOrgs = try? await authClient.fetchOrganizations(token: accessToken)

        // Detect account switch against either cached DB account or prior re-auth user.
        let previousLogin = await previousAccountLogin()
        let didSwitchAccount: Bool
        if let previousLogin,
            previousLogin.caseInsensitiveCompare(userResult.user.login) != .orderedSame
        {
            do {
                try await purgeAllGitHubCaches()
            } catch {
                // Never show one account's cached data to another: stop before the new token is saved.
                await activityLogStore.append(
                    ActivityEntry(
                        timestamp: now(),
                        category: .auth,
                        summary:
                            "Couldn't purge @\(previousLogin)'s cache; sign-in as @\(userResult.user.login) stopped",
                        endpointOrAction: "AuthCoordinator.accountSwitch",
                        outcome: .error,
                        redactedDetails: error.localizedDescription
                    )
                )
                throw LocalDataRemovalError(
                    "Couldn't clear the previous account's cached data, so sign-in was stopped to keep it private. Try again."
                )
            }
            didSwitchAccount = true
            // Clean up the previous account's remote Event Streams subscriptions before saving the new account's token.
            await onBeforeSessionInvalidation()
            await activityLogStore.append(
                ActivityEntry(
                    timestamp: now(),
                    category: .auth,
                    summary: "Switched GitHub account to @\(userResult.user.login); purged previous cache",
                    endpointOrAction: "AuthCoordinator.accountSwitch",
                    outcome: .ok
                )
            )
        } else {
            didSwitchAccount = false
        }

        let grantedScopes = userResult.grantedScopes.isEmpty ? tokenScopes : userResult.grantedScopes
        let session = AuthSession(
            accessToken: accessToken,
            user: userResult.user,
            scopes: grantedScopes,
            createdAt: now()
        )
        try await tokenStore.saveSession(session)

        let workspaces = await resolveValidatedWorkspaces(
            user: userResult.user,
            fetchedOrganizations: fetchedOrgs
        )
        let orgCount = max(workspaces.count - 1, 0)

        await activityLogStore.append(
            ActivityEntry(
                timestamp: now(),
                category: .auth,
                summary: "Signed in as @\(userResult.user.login) (\(orgCount) orgs)",
                endpointOrAction: "GET /user",
                outcome: .ok
            )
        )

        reauthReturnState = nil
        state = .signedIn(userResult.user)
        currentWorkspaces = workspaces
        await observer(AuthOutcome(state: state, workspaces: workspaces, didSwitchAccount: didSwitchAccount))
        return session
    }

    private func previousAccountLogin() async -> String? {
        if case .reauthenticationRequired(let prevUser, _) = reauthReturnState {
            return prevUser.login
        }
        if let cached = try? await cacheStore.cachedAccountLogin() {
            return cached
        }
        if let stored = try? await tokenStore.loadSession() {
            return stored.user.login
        }
        return nil
    }

    /// Attempts every purge even if one fails, so as much data as possible is removed, then rethrows the first failure.
    private func purgeAllGitHubCaches() async throws {
        var firstError: (any Error)?
        do { try await cacheStore.purgeAllCachedData() } catch { firstError = firstError ?? error }
        do { try await validatorStore.purgeAll() } catch { firstError = firstError ?? error }
        do { try await blobStore.purgeAll() } catch { firstError = firstError ?? error }
        if let firstError {
            throw firstError
        }
    }

    private static func buildWorkspaces(user: AuthenticatedUser, organizations: [WorkspaceSummary])
        -> [WorkspaceSummary]
    {
        let personal = WorkspaceSummary(
            scope: .personal(ownerLogin: user.login),
            displayName: user.displayName
        )
        return [personal] + organizations
    }
}
