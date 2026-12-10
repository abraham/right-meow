# GitHub App vs. OAuth App Authentication — Living Specification

> **Status:** Living Spec (Architecture Decision & Trade-Off Analysis)
> **Scope:** Comparing **GitHub OAuth App (`gho_`)** vs. **GitHub App User Access Token (`ghu_`)** for Right Meow's native macOS client (Device Flow, permissions, token lifecycle, API compatibility, and migration impact)
> **Related:** [github-api.md](./github-api.md) · [architecture.md](./architecture.md) · [core.md](./core.md) · [storage.md](./storage.md)

---

## 1. Purpose & Scope

Right Meow is a serverless, local-first macOS desktop application that acts strictly on behalf of the signed-in human user via GitHub's **OAuth Device Flow** (no backend server, no embedded client secret, and no autonomous bot identity).

This specification evaluates the two ways GitHub allows a native desktop client to obtain a user-scoped token:

1. **GitHub OAuth App** — issues a classic OAuth access token (`gho_...`) governed by coarse OAuth scopes (`repo`, `notifications`, `read:org`, `read:project`). *(Current baseline.)*
2. **GitHub App (User Access Token / user-to-server)** — issues a user-to-server token (`ghu_...`) governed by fine-grained GitHub App permissions and app installations.

**Explicit scope boundary:** For GitHub Apps, this spec focuses exclusively on **user access tokens (`ghu_...`)** obtained through Device Flow—not installation access tokens (`ghs_...`), server-side JWTs, or webhook-driven bot workflows.

---

## 2. How Both Models Work in a Native Desktop App

### 2.1 GitHub OAuth App (`gho_...`)
1. App calls `POST https://github.com/login/device/code` with `client_id` (`Ov...`) and `scope=repo notifications read:org read:project`.
2. User approves the requested scopes in the browser; app polls `POST https://github.com/login/oauth/access_token` without a client secret.
3. GitHub returns a non-expiring `gho_...` token with access to **every repository and organization the user can access**, subject to org-level OAuth App access restrictions and SAML SSO authorization.
4. `GET /user` returns `X-OAuth-Scopes`, letting the client inspect exact granted scopes at runtime.

### 2.2 GitHub App — User Access Token (`ghu_...`)
**Prerequisite:** Device Flow must be enabled in the GitHub App's settings; otherwise polling returns `device_flow_disabled`.

1. App calls `POST https://github.com/login/device/code` with `client_id` (`Iv1.` or `Iv23...`) and **no `scope` parameter**—permissions are defined statically on the GitHub App registration.
2. User authorizes the app in the browser; app polls `POST https://github.com/login/oauth/access_token` without a client secret.
3. GitHub returns a `ghu_...` **user access token** (plus, when token expiration is enabled, `expires_in` = 8 hours, a `refresh_token`, and `refresh_token_expires_in` = 6 months). Every API call made with a `ghu_...` token is constrained by the **intersection** of:
   - **The user's own GitHub permissions** (the app can never exceed what the signed-in user can do), **and**
   - **The GitHub App's configured permissions**, **and**
   - **Where the GitHub App is installed** (for repository-level permissions, private repositories and writes are visible only on repositories where the app is installed on the owning account or organization).
4. `GET /user` does **not** populate `X-OAuth-Scopes`; permissions are enforced server-side per resource and installation.
5. **Refresh (expiring tokens only):** app calls `POST https://github.com/login/oauth/access_token` with `client_id`, `grant_type=refresh_token`, and `refresh_token`. Per GitHub's docs, `client_secret` is required **unless the user access token was generated using the device flow**, so Right Meow can refresh locally with no backend and no embedded secret.

---

## 3. Side-by-Side Comparison

| Dimension | GitHub App (User Access Token, `ghu_`) | GitHub OAuth App (`gho_`) |
| :--- | :--- | :--- |
| **Permission granularity** | Fine-grained per resource (`Issues: R/W`, `Pull requests: R/W`, `Actions: R/W`, `Contents: R/W` for merges, `Metadata: R`, etc.); `Projects` is an **organization-only** permission (no user-owned Projects access) | Coarse scopes (`repo`, `notifications`, `read:org`, `read:project`) |
| **Repository reach** | Limited to repositories where the app is **installed** (plus public/account-level reads depending on endpoint) | All repositories the user can access (subject to org OAuth App policy and SAML SSO) |
| **Onboarding friction** | Higher: users/admins must install the app on their personal account and every org they want to track | Low: single Device Flow authorization immediately covers personal + permitted orgs |
| **Device Flow (no secret)** | Supported for initial sign-in (`POST /login/device/code` + poll); must be enabled in the app settings | Supported for initial sign-in (`POST /login/device/code` + poll) |
| **Token lifetime** | **8 hours** by default with a 6-month `refresh_token`; token expiration can optionally be disabled on the app | Non-expiring until revoked or unused for 1 year |
| **Serverless refresh** | Supported: tokens generated via Device Flow refresh with `client_id` + `refresh_token` only (no `client_secret`). The app must store the refresh token in Keychain, refresh before/after expiry, and fall back to Device Flow when the refresh token expires (6 months) or is revoked | No refresh needed |
| **Capability introspection** | No `X-OAuth-Scopes` header; capabilities must be assumed from app config or probed on demand | `X-OAuth-Scopes` returned on `GET /user` |
| **Primary rate limit** | Shares the user's single 5,000 req/hr REST budget (5,000 points/hr GraphQL) with every other app and PAT acting for that user; 15,000/hr when the app is owned by a GitHub Enterprise Cloud org | Same shared per-user budget; 15,000/hr when the app is owned or approved by a GitHub Enterprise Cloud org the user belongs to |
| **Enterprise / org approval** | Easier to justify to security teams (least privilege, repo-scoped installs), **but** requires per-org installation | Frequently blocked by orgs with strict policies against broad `repo` OAuth apps |
| **GitHub platform direction** | Recommended by GitHub for new integrations | Legacy model, still required for certain user-only APIs |

---

## 4. Right Meow API & Feature Compatibility

Every endpoint family defined in [github-api.md](./github-api.md) behaves differently under a GitHub App user access token vs. an OAuth App token:

| Right Meow Capability | Endpoints Used | GitHub App (User Access Token, `ghu_`) | GitHub OAuth App (`gho_`) |
| :--- | :--- | :--- | :--- |
| **Workspace work searches** | `POST /graphql` (`authoredPRs`, `assignedPRs`, `reviewRequestedPRs`, `assignedIssues`, `mentionedItems`, `namespaceItems`) | **Partial / install-gated:** private org/user repos only appear where the app is installed; requires `Issues: R`, `Pull requests: R`, `Checks: R`, `Statuses: R`, `Metadata: R` | Full support |
| **Projects (v2) Status** | GraphQL `projectItems` (for `mod.parked`) | **Org projects only:** requires the organization `Projects: Read` permission; GitHub Apps have no user-level Projects permission, so Status columns from **user-owned** projects (Personal workspace) are lost. Cannot rely on `X-OAuth-Scopes` detection | Supported for org and user projects (`read:project`, checked via `X-OAuth-Scopes`) |
| **Notifications feed** | `GET /notifications` | **Not supported:** GitHub's Notifications API does not accept GitHub App tokens | Full support (`notifications` scope) |
| **Mark notification done** | `DELETE /notifications/threads/{id}` | **Not supported:** unavailable without Notifications API support | Full support (`notifications` scope) |
| **Comments, Reviews, Close/Reopen** | `POST .../issues/{n}/comments`, `POST .../pulls/{n}/reviews`, `PATCH .../issues/{n}`, `PATCH .../pulls/{n}` | Supported on installed repos (`Issues: R/W`, `Pull requests: R/W`) | Full support (`repo`) |
| **Merge PR** | `PUT /repos/{owner}/{repo}/pulls/{n}/merge` | Supported on installed repos; **requires `Contents: Read & write`** (GitHub lists this endpoint under `Contents` only, re-introducing code write permission) | Full support (`repo`) |
| **Approve / Rerun Workflows** | `POST .../actions/runs/{id}/approve`, `.../rerun` | Supported on installed repos (`Actions: Read & write`) | Full support (`repo`) |
| **Org workspace discovery** | `GET /user/orgs` | **Likely broken:** GitHub documents that fine-grained tokens (which include GitHub App user access tokens) receive `200` with an **empty list**. GitHub App mode should discover orgs via `GET /user/installations` instead (needs verification) | Full support (`read:org`) |
| **Copilot Cloud Agent** *(preview)* | `GET /agents/tasks`, `POST .../issues/{n}/assignees`, `POST /agents/repos/{o}/{r}/tasks`, `RepoCopilotCapability` | **Needs verification** for `/agents/tasks` preview endpoints with `ghu_` tokens; repo mutations require app installation | Supported (subject to Copilot plan/org policy) |
| **Event Streams** *(preview)* | `GET/POST/DELETE /event-subscriptions`, SSE stream | **Needs verification** for `/event-subscriptions` preview endpoints with `ghu_` tokens | Supported (subject to org enablement) |

### Key Permission Nuance: PR Merge
One of the biggest selling points of a GitHub App is avoiding the broad `repo` scope's code-write access. However, because Right Meow supports **in-app PR merging** (`PUT /repos/{owner}/{repo}/pulls/{number}/merge`), a GitHub App requesting full Right Meow functionality still needs **`Contents: Read & write`** on installed repositories (GitHub's permission reference lists the merge endpoint under `Contents`, not `Pull requests`). Dropping `Contents: Write` would require removing in-app merging (or opening the PR on github.com to merge).

---

## 5. Detailed Pros & Cons

### 5.1 GitHub App (User Access Token)

**Pros**
- **Fine-grained, transparent permissions:** Each capability maps to an explicit permission (`Issues`, `Pull requests`, `Actions`, `Projects`), making security reviews concrete rather than blanket `repo` access.
- **Repository-scoped blast radius:** Users and org admins can install Right Meow only on selected repositories instead of exposing every repository across an entire organization.
- **Expiring user tokens (default):** Leaked access tokens expire in 8 hours instead of remaining valid indefinitely, and Device Flow tokens can be refreshed locally without a backend or client secret.
- **Aligned with GitHub's long-term roadmap:** New fine-grained authorization controls and enterprise governance features target GitHub Apps first.

**Cons**
- **Hard feature loss on `/notifications`:** Right Meow's notification ingestion (`GET /notifications`) and **Mark Done** action (`DELETE /notifications/threads/{id}`) do not work with GitHub App user access tokens.
- **Per-org installation friction:** A developer working across personal repos and 4 organizations cannot just sign in and go—the app must be installed on each account/organization (and org admins must approve installation requests). Without installation, an org workspace appears deceptively empty, and `GET /user/orgs` is documented to return an empty list for GitHub App user access tokens, so org discovery must be rebuilt around installations.
- **No user-owned Projects access:** GitHub Apps only have an organization `Projects` permission, so the Projects (v2) Status signal (`mod.parked`) is lost for user-owned projects.
- **Token refresh lifecycle:** Expiring `ghu_` tokens can be refreshed without a backend (Device Flow tokens need no `client_secret`), but Right Meow would have to store a refresh token in Keychain, refresh on expiry/`401`, persist the new refresh token returned by each refresh (serializing refreshes across concurrent requests), and send the user back through Device Flow when the 6-month refresh token expires or is revoked.
- **No `X-OAuth-Scopes` introspection:** Runtime feature gating (like conditionally requesting GraphQL `projectItems`) cannot inspect `X-OAuth-Scopes` and must use token-type detection or explicit capability probing.

### 5.2 GitHub OAuth App

**Pros**
- **Zero-install multi-org onboarding:** A single Device Flow sign-in immediately gives the user a working Personal workspace and access to every permitted organization.
- **Complete API coverage for personal developer tools:** Supports `/notifications`, `/notifications/threads/{id}`, GraphQL `projectItems` (`read:project`), `/user/orgs`, and cross-org search out of the box—the same reason CLI tools like `gh` use OAuth Apps.
- **Truly serverless native auth:** Device Flow requires no backend and no client secret, stores one Keychain token, and needs no refresh-token handling.
- **Simple scope introspection:** `X-OAuth-Scopes` allows safe, deterministic gating of optional GraphQL fields like `projectItems`.

**Cons**
- **Over-privileged `repo` scope:** Accessing private issues/PRs and performing reviews/comments requires `repo`, which also grants read/write access to repository contents, webhooks, and deploy keys.
- **Org OAuth App blocks:** Security-conscious organizations commonly restrict third-party OAuth Apps and decline approval requests for apps asking for `repo`.
- **Long-lived credentials:** Tokens remain valid until explicitly revoked or inactive for a year (mitigated locally by device-only macOS Keychain storage per [storage.md](./storage.md), but still wider exposure if exfiltrated).

---

## 6. Codebase Impact of Supporting GitHub App User Access Tokens

If Right Meow adds support for (or migrates to) GitHub App user access tokens, the following modules must change (paths are relative to `macos/Sources/`):

| Module / File | Required Change |
| :--- | :--- |
| `Domain/Auth/AuthModels.swift` | Extend `AuthSession` with token kind (`oauthApp` vs. `githubAppUser`), optional `expiresAt` / `refreshToken` / `refreshTokenExpiresAt`, and explicit capability flags instead of assuming `scopes` come from `X-OAuth-Scopes`. |
| `GitHubAPI/Auth/GitHubAuthClient.swift` | Omit `scope` from `POST /login/device/code` for GitHub App client IDs; decode `expires_in` / `refresh_token` / `refresh_token_expires_in` when present; add a secret-less `grant_type=refresh_token` call; discover org workspaces via `GET /user/installations` instead of `GET /user/orgs`; update `canReadProjects(grantedScopes:)` so `ghu_` tokens aren't treated as lacking project access purely because `X-OAuth-Scopes` is empty. |
| `AppCore/Coordinators/WorkspaceCoordinator+Sync.swift` | Drop `.notifications` from `primarySyncSources` for `ghu_` sessions so the sync never calls `GET /notifications` (no repeated `403` warnings). |
| `GitHubAPI/Clients/GitHubActionClient.swift` & `UI` action surfaces | Hide/disable **Mark Notification Done** when authenticated with a `ghu_` token. |
| `AppCore/Coordinators/AuthCoordinator.swift` | Refresh expiring `ghu_` tokens locally (persisting the rotated refresh token), fall back to Device Flow when the refresh token is expired or revoked, update the Sign-In permission disclosure list to match GitHub App permissions, and surface an actionable banner when an org workspace has no app installation. |
| `UI/Features/Auth/OnboardingView.swift` | Update the onboarding permission rows (currently OAuth scopes) to match GitHub App permissions. |
| `AppComposition/AppContainerFactory.swift` | Pass the token kind (not just stored `scopes`) to `GitHubSyncClient` so the `projectItems` gate works for `ghu_` sessions. |
| `AppComposition/AppDependencies.swift` & `AppCore/Contracts/AppConfiguration.swift` | Allow choosing OAuth App vs. GitHub App mode if BYO `RIGHT_MEOW_GITHUB_CLIENT_ID` supports both. Client ID prefixes are not reliable (legacy OAuth Apps use unprefixed hex IDs; GitHub Apps use `Iv1.` or `Iv23...`), so use explicit configuration before sign-in and the token prefix (`gho_` vs. `ghu_`) after sign-in. |

---

## 7. Decision & Re-Evaluation Triggers

### Current Decision
**Stay on a GitHub OAuth App (`Ov...`) as Right Meow's primary authentication model.**

For a local-first, serverless personal developer inbox that aggregates work across a user's personal account and multiple organizations—and relies on `GET /notifications` + `DELETE /notifications/threads/{id}`—an OAuth App delivers dramatically better onboarding (no per-org installation, working `GET /user/orgs` discovery) and full feature parity (notifications and user-owned Projects). Token refresh is **not** a blocker: Device Flow `ghu_` tokens refresh without a backend or client secret.

### Advanced: Bring Your Own Token
Onboarding offers an opt-in **Advanced: Bring your own token** option as an alternative to Device Flow. It accepts:
- **GitHub CLI token:** `gh auth refresh --scopes repo,notifications,read:org,read:project && gh auth token | pbcopy`.
- **Classic personal access token** with the same scopes. Fine-grained tokens are not recommended: the Notifications API rejects them and they report no `X-OAuth-Scopes`.

The token is verified with `GET /user`, stored in Keychain like a Device Flow token, and missing scopes are logged as an Activity Log warning.

### When to Revisit or Add Optional GitHub App Support
Re-evaluate adopting GitHub App user access tokens (either as primary auth or as an opt-in BYO Client ID mode) when one or more of the following become true:

1. **GitHub enables Notifications API support for GitHub App user access tokens**, closing the largest functional gap.
2. **Enterprise adoption requires least-privilege / repo-scoped authorization** where org admins reject `repo`-scoped OAuth Apps and are willing to install Right Meow per org (potentially without `Contents: Write` if PR merge opens in the browser).
3. **GitHub adds a user-level `Projects` permission for GitHub Apps**, restoring Projects (v2) Status for user-owned projects.

### Pre-Migration Verification Checklist
Before shipping GitHub App user access token support, verify against live GitHub APIs with a real `ghu_` token:
- [ ] `GET /agents/tasks` and `POST /agents/repos/{owner}/{repo}/tasks` (Copilot Cloud Agent preview) behavior.
- [ ] `GET/POST/DELETE /event-subscriptions` and SSE Event Streams behavior.
- [ ] `GET /user/orgs` result (documented empty list) and `GET /user/installations` as the org-discovery replacement.
- [ ] GraphQL `projectItems` behavior with the org `Projects: Read` permission, for user-owned projects, and partial-null handling when an org lacks the permission.
- [ ] `PUT /repos/{owner}/{repo}/pulls/{number}/merge` succeeds with `Contents: Write` (and without `Pull requests: Write`).
- [ ] Secret-less `grant_type=refresh_token` refresh of a Device Flow `ghu_` token, including refresh token rotation and behavior when the refresh token has expired or been revoked.
