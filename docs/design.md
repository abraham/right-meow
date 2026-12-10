# Design Specification — Screens, Layouts & Interactions

> **Status:** Living Spec · v1 (Baseline)
> **Scope:** Screen inventory, macOS window chrome, layout anatomy, keyboard shortcuts, interaction rules, microcopy, accessibility, and ASCII wireframes *(implementation threading, `AsyncState` types, and motion tokens live in [ui.md](./ui.md))*
> **Related:** [architecture.md](./architecture.md) · [ui.md](./ui.md) · [prioritization-engine.md](./prioritization-engine.md) · [github-api.md](./github-api.md) · [storage.md](./storage.md) · [ai.md](./ai.md)

---

## 1. Window Anatomy & Layout Geometry

Right Meow is a single-window, focus-first macOS desktop app with a persistent unified toolbar, a centered Focus Card stage, an optional right-hand Activity Log sidebar, and a standard macOS Settings window (`⌘,`).

| Region | Sizing & Behavior |
| :--- | :--- |
| **Main Window** | Default `900 × 660 pt` (minimum `700 × 540 pt`); remembers size and position across launches. |
| **Unified Header Bar** | `52 pt` height (`windowToolbarStyle(.unified)`). Left: Workspace Switcher pill. Right: Sync status / partial-warning pill, manual refresh (`⌘R`), Settings (`⌘,`), and Activity Log toggle (`⌘L`). |
| **Focus Stage** | Horizontally centered single-column canvas (`maxWidth: 740 pt`, horizontal padding `28 pt`) so only **one** task commands attention at a time. |
| **Activity Log Sidebar** | Toggleable right-hand drawer (`default: 320 pt`, resizable `280–420 pt`), translucent `.regularMaterial`, slides in/out with `Motion.drawer` (~190 ms). |
| **Settings Window** | Standard macOS tabbed Preferences window (`580 × 440 pt`, non-modal, `⌘,`). |

---

## 2. Global Keyboard Shortcuts

Single-letter shortcuts are active on the Focus Stage and **automatically suppressed** whenever any text field or inline composer has keyboard focus.

| Shortcut | Action | Context |
| :--- | :--- | :--- |
| `⌘R` | Force manual refresh (conditional `ETag` / `If-Modified-Since`) | Main window |
| `⌘L` | Toggle Activity Log sidebar | Main window |
| `⌘,` | Open Settings window | App-wide |
| `⌘K` | Open Workspace Switcher popover | Main window |
| `O` | Open focused task on GitHub in default browser | Focus Card (`.success`) |
| `C` | Expand inline Comment composer | Focus Card (`.success`) |
| `A` | Expand inline PR Review composer in `Approve` mode | PR Focus Card |
| `R` | Expand inline PR Review composer in `Request Changes` mode | PR Focus Card |
| `W` | Approve and run pending GitHub Actions workflows | PR with workflows awaiting approval |
| `M` | Mark notification thread as read | Card with unread notification |
| `D` | Open Delegate to Copilot Cloud Agent sheet | Issue / Workspace |
| `S` | Open Snooze / Skip popover | Focus Card (`.success`) |
| `→` | Skip focused task for this session | Focus Card (`.success`) |
| `⌘↩` | Submit active inline composer or confirm active dialog | Composer / Sheet |
| `Esc` | Dismiss active popover, sheet, or inline composer *(prompts if unsaved draft)* | Overlay / Composer |

---

## 3. Screen Index

1. [Onboarding & Sign-In (`signedOut`)](#screen-1-onboarding--sign-in)
2. [OAuth Device Flow Verification (`verifyingDevice`)](#screen-2-oauth-device-flow-verification)
3. [Main Focus Screen — `.success` (PR, Copilot Session, Issue)](#screen-3-main-focus-screen--success-populated)
4. [Main Focus Screen — `.initial` & `.loading` (Skeleton)](#screen-4-main-focus-screen--initial--loading-skeleton)
5. [Main Focus Screen — `.success` Degraded (`isRefreshing` & `partialWarnings`)](#screen-5-main-focus-screen--success-degraded-refreshing--partial-warnings)
6. [Main Focus Screen — `.success` Empty (All Caught Up)](#screen-6-main-focus-screen--success-empty-all-caught-up)
7. [Main Focus Screen — `.failure` (Fatal Error & Recovery)](#screen-7-main-focus-screen--failure-fatal-error--recovery)
8. [Workspace Switcher Popover (`⌘K`)](#screen-8-workspace-switcher-popover)
9. [Inline Composer — Comment & PR Review](#screen-9-inline-composer--comment--pr-review)
10. [Consequential Action Confirmation Sheet (Close / Reopen)](#screen-10-consequential-action-confirmation-close--reopen)
11. [Delegate to Copilot Cloud Agent Sheet (`D`)](#screen-11-delegate-to-copilot-cloud-agent-sheet)
12. [Snooze / Skip Popover & Manage Snoozed Sheet (`S`)](#screen-12-snooze--skip-popover--manage-snoozed-sheet)
13. [Activity Log Sidebar (`⌘L`)](#screen-13-activity-log-sidebar)
14. [Settings Window (`⌘,`)](#screen-14-settings-window)

---

## Screen 1: Onboarding & Sign-In

- **State:** `AuthViewState.signedOut` (no valid session in Keychain).
- **Rules:** Clearly explain every requested GitHub permission before starting OAuth Device Flow; reassure that tokens live solely in macOS Keychain. Displays the `/\_/\` cat mark with subtle blink flourish.
- **Advanced: Bring your own token:** A collapsed `Advanced: Bring your own token` disclosure (progressive disclosure, secondary styling) expands a card for signing in with the user's own GitHub token instead of Device Flow. It shows the copyable command `gh auth refresh --scopes repo,notifications,read:org,read:project && gh auth token | pbcopy` (the token goes to the clipboard, never the terminal), links to creating a classic personal access token with the same scopes, and offers a `SecureField` plus `[ Sign In ]`. While GitHub verifies the token the button shows `Verifying...`; a rejected token shows an inline error in the card. The pasted token is dropped from UI state once signed in.

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ ● ● ●                         Right Meow                                │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                         │
│                                /\_/\                                    │
│                               ( o.o )                                   │
│                                > ^ <                                    │
│                                                                         │
│                         Focus on one GitHub                             │
│                           task at a time.                               │
│                                                                         │
│   ┌─────────────────────────────────────────────────────────────────┐   │
│   │ Permissions requested via GitHub OAuth Device Flow:             │   │
│   │  • repo           Read/act on issues, PRs, reviews & Copilot    │   │
│   │  • notifications  Read and mark notifications as read           │   │
│   │  • read:org       List organizations for the workspace switcher │   │
│   │  • read:project   Read project columns to rank Backlog lower    │   │
│   │                                                                 │   │
│   │ Tokens are stored locally in macOS Keychain.                    │   │
│   └─────────────────────────────────────────────────────────────────┘   │
│                                                                         │
│                   [  Sign in with GitHub  →  ]                          │
│                                                                         │
│                   › Advanced: Bring your own token                      │
│   ┌─────────────────────────────────────────────────────────────────┐   │
│   │ (expanded) Run this in Terminal to copy a GitHub CLI token:     │   │
│   │  gh auth refresh --scopes repo,notifications,...     [ Copy ]   │   │
│   │ Or create a classic token with the same scopes.                 │   │
│   │  [ •••••••••••••••••••••••••••••••••••••••••••• ]  [ Sign In ]  │   │
│   └─────────────────────────────────────────────────────────────────┘   │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## Screen 2: OAuth Device Flow Verification

- **State:** `AuthViewState.verifyingDevice(challenge, pollStatus)`.
- **Rules:**
  - Clicking `[ Copy ]` copies `user_code` to the clipboard and morphs the button label to `[ ✓ Copied ]` for `1.2 s`.
  - Clicking `[ Open github.com/login/device ↗ ]` opens the browser *and* auto-copies the code if not yet copied. If the browser can't be opened, an inline error under the button gives the verification address as selectable text and logs an `Auth` Activity Log error. The error clears on the next attempt or on sign-in.
  - Explicitly renders polling sub-states: `waiting` (countdown timer), `slow_down` (silent interval bump), `expired` (shows `[ Request New Code ]`), and `denied` / `networkError` (shows retry).

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ ● ● ●                         Right Meow                                │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                         │
│                     Connect your GitHub account                         │
│                                                                         │
│   1. Copy this verification code:                                       │
│                                                                         │
│                   ┌───────────────────────────┐                         │
│                   │     W D J B - M J H T     │  [ Copy ]               │
│                   └───────────────────────────┘                         │
│                                                                         │
│   2. Authorize in your browser:                                         │
│                                                                         │
│                [ Open github.com/login/device ↗ ]                       │
│                                                                         │
│         ◌ Waiting for GitHub authorization... (expires in 14:32)        │
│                                                                         │
│                           [ Cancel ]                                    │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## Screen 3: Main Focus Screen — `.success` (Populated)

- **State:** `AsyncState.success(queue, metadata)` where `queue.focusedTask != nil`.
- **Card Anatomy:**
  1. **Meta row:** Kind + identifier (`PR #418`, `ISSUE #884`, `✦ COPILOT SESSION`) · `owner/repo` · `[ Open on GH ↗ ]`.
  2. **Title:** High-contrast title (max 3 lines, expandable).
  3. **`WHY THIS IS NEXT`:** Top **1–3** `RankingReason` badges from `Domain`, color-coded by severity (`critical`, `high`, `normal`).
  4. **Context:** Scannable bullet summary (branch & diff stats, exact failing check names, latest human comment snippet, Copilot session status, and merged `TaskSource` provenance).
  5. **Action Bar:** Context-aware v1 in-app actions (left) + local deferral controls `[ ◷ Snooze ▾ ] [ Skip → ]` (right).
  6. **Queue Footer:** Rolling `.numericText()` count (`1 of 14 queued in Personal`) + subtle one-line preview of `#2` (`Next up: ...`).

### 3a. Pull Request (Authored Blocker or Review Request)

```text
┌───────────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [ ▾ Personal (abraham) ]          Updated 12s ago  [↻]   [⚙]  [☰ Log]      │
├───────────────────────────────────────────────────────────────────────────────────┤
│                                                                                   │
│  ┌─────────────────────────────────────────────────────────────────────────────┐  │
│  │  PR #418 · abraham/right-meow                              [ Open on GH ↗ ] │  │
│  │  Fix pagination race when switching organizations rapidly                   │  │
│  │                                                                             │  │
│  │  WHY THIS IS NEXT                                                           │  │
│  │  ┌─────────────────────┐ ┌─────────────────────┐ ┌───────────────────────┐  │  │
│  │  │ ! Merge conflict    │ │ ✕ 2 checks failing  │ │ ✎ Changes requested   │  │  │
│  │  └─────────────────────┘ └─────────────────────┘ └───────────────────────┘  │  │
│  │                                                                             │  │
│  │  CONTEXT                                                                    │  │
│  │  • Branch: fix/org-switch-race → main   (+142 / -38 · 4 files)              │  │
│  │  • Failing: swift-test (macOS 26), lint-check                               │  │
│  │  • Review from @octocat (18m ago): "Cancel the prior Task before swap."     │  │
│  │  • Sources: Authored PR · Direct Mention · Unread Notification              │  │
│  ├─────────────────────────────────────────────────────────────────────────────┤  │
│  │  ACTIONS                                                                    │  │
│  │  [ Comment ]  [ Approve ]  [ Request Changes ]  [ Close PR ]                │  │
│  │  [ ✓ Mark Read ]  [ ✦ Delegate to Copilot ]        [ ◷ Snooze ▾ ] [ Skip → ]│  │
│  └─────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                   │
│  1 of 14 queued in Personal  ·  Next up: Review PR #412 (abraham/ui-kit)          │
└───────────────────────────────────────────────────────────────────────────────────┘
```

### 3b. Copilot Cloud Agent Session Review

```text
┌───────────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [ ▾ acme-org ]                    Updated 34s ago  [↻]   [⚙]  [☰ Log]      │
├───────────────────────────────────────────────────────────────────────────────────┤
│                                                                                   │
│  ┌─────────────────────────────────────────────────────────────────────────────┐  │
│  │  ✦ COPILOT SESSION · acme-org/api-server                   [ Open on GH ↗ ] │  │
│  │  Task: Add rate-limit backoff headers to GraphQL client                     │  │
│  │                                                                             │  │
│  │  WHY THIS IS NEXT                                                           │  │
│  │  ┌───────────────────────────┐ ┌─────────────────────────┐                  │  │
│  │  │ ⏸ Copilot waiting for you │ │ Linked PR #892 ready    │                  │  │
│  │  └───────────────────────────┘ └─────────────────────────┘                  │  │
│  │                                                                             │  │
│  │  SESSION STATUS                                                             │  │
│  │  • State: waiting_for_user  (updated 6m ago)                                │  │
│  │  • Linked PR: #892 · All 6 checks passing · Clean merge                     │  │
│  │  • Summary: Implemented Retry-After parsing; awaiting review on retry cap.  │  │
│  ├─────────────────────────────────────────────────────────────────────────────┤  │
│  │  ACTIONS                                                                    │  │
│  │  [ Review PR #892 ]  [ Comment ]  [ Approve ]  [ Request Changes ]          │  │
│  │  [ ✓ Mark Read ]                                   [ ◷ Snooze ▾ ] [ Skip → ]│  │
│  └─────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                   │
│  1 of 9 queued in acme-org  ·  Next up: Issue #884 (Assign or triage)             │
└───────────────────────────────────────────────────────────────────────────────────┘
```

### 3c. Issue / Mention / Notification

- Same Focus Card anatomy with issue-specific actions: `[ Comment ]`, `[ Close Issue ]` (or `[ Reopen Issue ]` when a closed issue is surfaced via an unread notification/mention), `[ ✦ Assign to Copilot ]`, `[ ✓ Mark Done ]` (shown only when `notificationThreadID != nil`), `[ ◷ Snooze ▾ ]`, and `[ Skip → ]`.

---

## Screen 4: Main Focus Screen — `.initial` & `.loading` (Skeleton)

- **States:** `AsyncState.initial` (neutral pre-fetch state, immediately triggering `.loading` on workspace appearance) and `AsyncState.loading(statusMessage)` (cold workspace with no local cache).
- **Rules:** Skeleton geometry mirrors the populated Focus Card to prevent layout jump; subtle GPU shimmer runs on placeholder blocks (static gray fill when Reduce Motion is enabled). Header Workspace Switcher and Activity Log toggle remain responsive during loading.

```text
┌───────────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [ ▾ Personal (abraham) ]          ◌ Syncing sources...   [⚙]  [☰ Log]      │
├───────────────────────────────────────────────────────────────────────────────────┤
│                                                                                   │
│  ┌─────────────────────────────────────────────────────────────────────────────┐  │
│  │  ░░░░░░░░░░░░░░░░░░░░                                       ░░░░░░░░░░░░░   │  │
│  │  █████████████████████████████████████████████████░░░░░░                    │  │
│  │                                                                             │  │
│  │  ░░░░░░░░░░░░░                                                              │  │
│  │  ┌──────────────────┐ ┌─────────────────────┐                               │  │
│  │  │ ░░░░░░░░░░░░░░░░ │ │ ░░░░░░░░░░░░░░░░░░░ │                               │  │
│  │  └──────────────────┘ └─────────────────────┘                               │  │
│  │                                                                             │  │
│  │  ████████████████████████████████████████████████████████████               │  │
│  │  ███████████████████████████████████████████                                │  │
│  │  ████████████████████████████████                                           │  │
│  ├─────────────────────────────────────────────────────────────────────────────┤  │
│  │  [ ░░░░░░░ ]  [ ░░░░░░░░ ]  [ ░░░░░░░░░░░ ]                 [ ░░░░░ ] [ ░░ ]│  │
│  └─────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                   │
│  Fetching issues, PRs, notifications, reviews, and Copilot sessions...            │
└───────────────────────────────────────────────────────────────────────────────────┘
```

---

## Screen 5: Main Focus Screen — `.success` Degraded (`isRefreshing` & `partialWarnings`)

- **State:** `AsyncState.success(queue, metadata)` with `metadata.isRefreshing == true` and/or `!metadata.partialWarnings.isEmpty` (also covers `.failure(error, previous: cachedQueue)` when a background refresh fails but cached content stays usable).
- **Rules:**
  - **Never** unmount or flash the active Focus Card during refresh.
  - Show a compact inline header spinner (`◌ Refreshing...`) and warning count badge (`[⚠ 1]`).
  - Render a dismissible amber banner above the Focus Card summarizing degraded sources (e.g., rate-limit reset time or SAML SSO authorization link); `[ Details ]` opens the Activity Log sidebar filtered to `Errors`.

```text
┌───────────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [ ▾ acme-org ]                 ◌ Refreshing...  [⚠ 1]   [⚙]  [☰ Log]       │
├───────────────────────────────────────────────────────────────────────────────────┤
│  ┌─────────────────────────────────────────────────────────────────────────────┐  │
│  │ ⚠ Partial results: Notifications rate-limited (resets 12:34 PM);            │  │
│  │   Copilot tasks unavailable for 1 SSO-restricted repo.   [ Details ] [ ✕ ]  │  │
│  └─────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                   │
│  ┌─────────────────────────────────────────────────────────────────────────────┐  │
│  │  ISSUE #884 · acme-org/payments                            [ Open on GH ↗ ] │  │
│  │  Webhook signature verification fails on empty payload                      │  │
│  │                                                                             │  │
│  │  WHY THIS IS NEXT                                                           │  │
│  │  ┌──────────────────────┐ ┌─────────────────────┐                           │  │
│  │  │ @ Direct mention     │ │ ● Assigned to you   │                           │  │
│  │  └──────────────────────┘ └─────────────────────┘                           │  │
│  │                                                                             │  │
│  │  CONTEXT                                                                    │  │
│  │  • @sara (11m ago): "@abraham can you confirm if we should reject 0-byte?"  │  │
│  ├─────────────────────────────────────────────────────────────────────────────┤  │
│  │  ACTIONS                                                                    │  │
│  │  [ Comment ]  [ Close Issue ]  [ ✦ Assign to Copilot ]                      │  │
│  │  [ ✓ Mark Read ]                                   [ ◷ Snooze ▾ ] [ Skip → ]│  │
│  └─────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                   │
│  1 of 6 queued in acme-org (showing cached + partial live results)                │
└───────────────────────────────────────────────────────────────────────────────────┘
```

---

## Screen 6: Main Focus Screen — `.success` Empty (All Caught Up)

- **State:** `AsyncState.success(emptyQueue, metadata)`.
- **Rules:** Celebratory, calm Inbox Zero state featuring the `/\_/\` cat flourish + brief non-blocking sparkle burst (~220 ms). Offers quick actions to check again, start a standalone Copilot task, or inspect locally snoozed items (if `snoozedCount > 0`).

```text
┌───────────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [ ▾ Personal (abraham) ]          Updated just now [↻]   [⚙]  [☰ Log]      │
├───────────────────────────────────────────────────────────────────────────────────┤
│                                                                                   │
│                                  /\_/\  ✓                                         │
│                                 ( ^.^ )                                           │
│                                  > ^ <                                            │
│                                                                                   │
│                          All caught up in Personal                                │
│                  No issues, PR blockers, reviews, mentions,                       │
│                    or Copilot sessions need attention.                            │
│                                                                                   │
│             [ ↻ Check Again ]     [ ✦ New Copilot Task ]                          │
│                                                                                   │
│                   3 snoozed tasks hidden · [ View Snoozed ]                       │
│                                                                                   │
└───────────────────────────────────────────────────────────────────────────────────┘
```

---

## Screen 7: Main Focus Screen — `.failure` (Fatal Error & Recovery)

- **State:** `AsyncState.failure(error, previous: nil, retry)`.
- **Rules:** Displays plain-language diagnosis (never raw stack traces), the primary recovery action (`Try Again`, `Re-authenticate` for 401, or `Authorize SSO ↗` when an SSO URL is provided), and a direct button to open the Activity Log sidebar.

```text
┌───────────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [ ▾ acme-org ]                     Sync failed   [↻]     [⚙]  [☰ Log]      │
├───────────────────────────────────────────────────────────────────────────────────┤
│                                                                                   │
│                                    !                                              │
│                                                                                   │
│                       Couldn't load tasks from GitHub                             │
│           HTTP 401 Unauthorized — Your OAuth token expired or                     │
│           requires SAML SSO authorization for acme-org.                           │
│                                                                                   │
│            [ ↻ Try Again ]   [ Re-authenticate ]   [ Open Activity Log ]          │
│                                                                                   │
└───────────────────────────────────────────────────────────────────────────────────┘
```

---

## Screen 8: Workspace Switcher Popover

- **Trigger:** Header selector pill or `⌘K`.
- **Rules:**
  - Always pins `Personal (<login>)` at the top with subtitle `"Repos owned by @<login>"`.
  - Lists organizations alphabetically with right-aligned cached queued counts (monospaced digits).
  - Organizations requiring SAML SSO show an amber warning icon and direct click-through to authorize.
  - Selecting a workspace immediately cancels any prior in-flight workspace fetch and transitions smoothly.

```text
  [ ▾ Personal (abraham) ]
  ┌───────────────────────────────────────────────┐
  │  ✓  Personal (abraham)                   14   │
  │     Repos owned by @abraham                   │
  ├───────────────────────────────────────────────┤
  │  ORGANIZATIONS                                │
  │     acme-org                              9   │
  │     open-source-collective                2   │
  │     design-systems                        0   │
  ├───────────────────────────────────────────────┤
  │  ⚠  corp-enterprise (SSO auth required)   ↗   │
  └───────────────────────────────────────────────┘
```

---

## Screen 9: Inline Composer — Comment & PR Review

- **Trigger:** `[ Comment ]` (`C`), `[ Approve ]` (`A`), or `[ Request Changes ]` (`R`).
- **Rules:**
  - Expands inline inside the Focus Card (`Motion.drawer`) so the user keeps full PR/issue context visible.
  - Pins the Focus Card against background refreshes while open (`actionState != .idle`).
  - `Request Changes` and `Comment Only` require non-empty text; `Approve` allows an optional body.
  - On `.submitting`: button morphs to `[ ◌ Submitting... ]` and disables duplicate submission.
  - On `.failed`: displays an inline red error banner **without** clearing or closing the draft, replacing submit with `[ ↻ Retry Submit ]`.

### Ready / Submitting

```text
┌─────────────────────────────────────────────────────────────────────────────────┐
│  PR REVIEW · PR #418                                                     [ ✕ ]  │
│                                                                                 │
│  Mode:  ( ) Comment Only   ( ) Approve   (•) Request Changes                    │
│                                                                                 │
│  ┌───────────────────────────────────────────────────────────────────────────┐  │
│  │ Looks solid overall — please cancel the previous in-flight Task before    │  │
│  │ replacing the workspace scope so stale responses can't overwrite state.   │  │
│  │                                                                           │  │
│  └───────────────────────────────────────────────────────────────────────────┘  │
│                                                                                 │
│  ⌘↩ to submit                              [ Cancel ]  [ ◌ Submitting... ]      │
└─────────────────────────────────────────────────────────────────────────────────┘
```

### Failed (Draft Preserved)

```text
┌─────────────────────────────────────────────────────────────────────────────────┐
│  PR REVIEW · PR #418                                                     [ ✕ ]  │
│  ┌───────────────────────────────────────────────────────────────────────────┐  │
│  │ ✕ Failed to submit review (HTTP 422: Pull request is already closed).     │  │
│  └───────────────────────────────────────────────────────────────────────────┘  │
│  ┌───────────────────────────────────────────────────────────────────────────┐  │
│  │ Looks solid overall — please cancel the previous in-flight Task before... │  │
│  └───────────────────────────────────────────────────────────────────────────┘  │
│                                           [ Discard ]  [ ↻ Retry Submit ]       │
└─────────────────────────────────────────────────────────────────────────────────┘
```

---

## Screen 10: Consequential Action Confirmation (Close / Reopen / Merge)

- **State:** `ActionState.confirming` → `.submitting` → `.succeeded` / `.failed`.
- **Rules:**
  - Always confirm destructive or state-changing GitHub mutations before sending the API request. Issues include a `Completed` vs. `Not planned` reason toggle; PRs confirm closing/reopening directly.
  - **Reopen entry points:** (1) Closed items surfaced via unread notifications/mentions show `[ Reopen Issue ]` / `[ Reopen PR ]` directly on the Focus Card; (2) immediately after closing an open issue or PR, a non-blocking `5 s` bottom toast (`"Closed #884 · [ Undo / Reopen ]"`) lets the user reopen it in one click (`PATCH` with `state: "open"`).
  - **Merge:** PR cards show a green `[ ⑂ Merge ]` button, first among the PR actions, when GitHub reports the PR can merge right now: open, not a draft, merge state clean (no conflicts, branch protection satisfied; taken from the focused PR's REST `mergeable_state`, falling back to a resolved GraphQL `mergeStateStatus`). It opens a confirmation sheet that loads the repo's allowed methods, preselects the viewer's default (`viewerDefaultMergeMethod`), and offers a radio picker when more than one method is allowed. The button is titled after the method (`Merge PR` / `Squash and Merge` / `Rebase and Merge`). The merge sends the head commit shown in the sheet; if the PR changed meanwhile, GitHub's `409` is shown inline. Merging can't be undone, so there is no Undo toast, and the head branch is kept.

```text
          ┌───────────────────────────────────────────────────────────┐
          │  Close Issue #884?                                        │
          │                                                           │
          │  "Webhook signature verification fails on empty payload"  │
          │  in acme-org/payments                                     │
          │                                                           │
          │  Reason:  (•) Completed   ( ) Not planned                 │
          │                                                           │
          │                          [ Cancel ]   [ Close Issue ]     │
          └───────────────────────────────────────────────────────────┘
```

---

## Screen 11: Delegate to Copilot Cloud Agent Sheet

- **Trigger:** `[ ✦ Assign to Copilot ]` (`D`) on an issue, or `[ ✦ New Copilot Task ]` from Inbox Zero / menu.
- **Rules:**
  - Checks cached `repo_capabilities` (`suggestedActors` containing `copilot-swe-agent`) before enabling submission; shows an inline loading spinner while checking if uncached.
  - Supports two modes: **Assign Issue** (`POST /repos/{owner}/{repo}/issues/{number}/assignees` with optional `agent_assignment`) and **Start Standalone Task** (`POST /agents/repos/{owner}/{repo}/tasks`).
  - Requires explicit confirmation before launching a cloud agent session.
  - When unavailable on the repository, displays a clear informational fallback with a link to GitHub repo settings rather than a cryptic API error.

### Available State

```text
┌───────────────────────────────────────────────────────────────────────────┐
│  ✦ Delegate to Copilot Cloud Agent                                  [ ✕ ] │
├───────────────────────────────────────────────────────────────────────────┤
│  Mode:  [ Assign Issue #884 ]  [ Start Standalone Task ]                  │
│                                                                           │
│  Target repository:   [ acme-org/payments                          ▾ ]    │
│  Base branch:         [ main                                       ▾ ]    │
│  Model (optional):    [ Auto (default)                             ▾ ]    │
│  Custom agent:        [ None                                       ▾ ]    │
│                                                                           │
│  Custom instructions / Prompt:                                            │
│  ┌─────────────────────────────────────────────────────────────────────┐  │
│  │ Add a regression test for 0-byte webhook payloads and reject empty  │  │
│  │ bodies with HTTP 400 before HMAC verification.                      │  │
│  └─────────────────────────────────────────────────────────────────────┘  │
│                                                                           │
│  [✓] Confirm: Copilot will open a branch & draft PR in acme-org/payments  │
│                                                                           │
│                                      [ Cancel ]  [ ✦ Assign to Copilot ]  │
└───────────────────────────────────────────────────────────────────────────┘
```

### Unavailable Fallback State

```text
┌───────────────────────────────────────────────────────────────────────────┐
│  ✦ Delegate to Copilot Cloud Agent                                  [ ✕ ] │
├───────────────────────────────────────────────────────────────────────────┤
│  ┌─────────────────────────────────────────────────────────────────────┐  │
│  │ ℹ Copilot cloud agent is not enabled for acme-org/payments          │  │
│  │   (copilot-swe-agent not listed in repository suggestedActors).     │  │
│  └─────────────────────────────────────────────────────────────────────┘  │
│                                          [ Open Repo Settings ↗ ] [ Done ]│
└───────────────────────────────────────────────────────────────────────────┘
```

---

## Screen 12: Snooze / Skip Popover & Manage Snoozed Sheet

- **Trigger:** `[ ◷ Snooze ▾ ]` (`S`) or `[ View Snoozed ]` on Inbox Zero / Settings.
- **Rules:**
  - Snoozes are persisted locally in `user-state.sqlite` and never mutate GitHub.
  - Choosing a preset immediately transitions the Focus Card downward (`Motion.cardSwap`) to the next task.
  - `Manage snoozed items (N)...` opens a compact sheet listing snoozed titles, remaining time, and a one-click `[ Wake Now ]` button per item.

```text
  [ ◷ Snooze ▾ ]
  ┌───────────────────────────────────┐
  │  Snooze for 1 hour                │
  │  Later today (4:00 PM)            │
  │  Tomorrow morning (9:00 AM)       │
  │  Next week (Mon 9:00 AM)          │
  ├───────────────────────────────────┤
  │  Skip for this session            │
  ├───────────────────────────────────┤
  │  Manage snoozed items (3)...      │
  └───────────────────────────────────┘
```

---

## Screen 13: Activity Log Sidebar

- **Trigger:** Header `[☰ Log]` button or `⌘L` (also opened automatically to the `Errors` filter when clicking `[ Details ]` on a warning banner).
- **Rules:**
  - Shows newest entries first with monospaced timestamp, outcome icon, category/HTTP status, latency (`ms`), and concise summary.
  - Clicking any row expands redacted details (`token=[REDACTED]`, rate-limit reset time, GraphQL cost).
  - Entries about a GitHub page show a `[↗]` button (`"Open on GitHub"`) that opens it in the browser. Actions link the task they touched (e.g. `Merged PR #418` → the PR). REST API traces link the repository, issue, PR, or commit in their path. GraphQL and notification traces have no page and stay unlinked. Copied text appends the link as `<https://github.com/…>`.
  - Footer shows bounded count (`42 / 500 entries`), `[ Copy ]` (copies redacted text summary), and `[ Clear ]`.
  - Renders its own clean `.empty` state (`"No activity recorded yet."`) after clearing.

```text
┌────────────────────────────────────────────────────────┬─────────────────────────────────┐
│ ● ● ●  [ ▾ Personal ]           Updated 12s ago  [↻]   │ Activity Log             [ ✕ ]  │
├────────────────────────────────────────────────────────┼─────────────────────────────────┤
│                                                        │ [All] [API] [Actions] [Errors]  │
│                                                        ├─────────────────────────────────┤
│              (Main Focus Task Card)                    │ 12:20:48  ✓ ACTION   210ms      │
│                                                        │ Mark read · PR #418             │
│                                                        ├─────────────────────────────────┤
│                                                        │ 12:20:41  ✓ GET 200  184ms      │
│                                                        │ /agents/tasks (2 sessions)      │
│                                                        ├─────────────────────────────────┤
│                                                        │ 12:20:41  ⚠ GET 403  142ms      │
│                                                        │ /notifications (rate limited)   │
│                                                        │ ▸ Reset: 12:34 PM · 0/5000 left │
│                                                        ├─────────────────────────────────┤
│                                                        │ 12:20:40  ✓ POST 200 265ms      │
│                                                        │ GraphQL PR status enrichment    │
│                                                        │   (12 PRs · 1 page)             │
│                                                        ├─────────────────────────────────┤
│                                                        │ 12:18:12  ✓ ACTION   318ms      │
│                                                        │ Assign to Copilot · Issue #884  │
│                                                        │   base=main · token=[REDACTED]  │
│                                                        ├─────────────────────────────────┤
│                                                        │ 42 / 500 entries  [Copy] [Clear]│
└────────────────────────────────────────────────────────┴─────────────────────────────────┘
```

---

## Screen 14: Settings Window

- **Trigger:** `⌘,` or header `[⚙]` button.
- **Tabs:**
  - **Account:** Signed-in user, granted OAuth scopes, org SSO status list, `[ Clear Local Cache ]` (wipes `github-cache.sqlite` + `blobs/` without losing snoozes), and `[ Sign Out ]`.
  - **Ranking:** Preset selector (`Balanced`, `Unblock Team`, `Ship My PRs`, `Inbox Triage`) + rule toggles from [prioritization-engine.md](./prioritization-engine.md).
  - **Signals:** Grouped list of every deterministic ranking signal, modifier, and time dynamic with up/down steppers (`0.1×`–`2.0×`, default `1.0×`) and `[ Reset All ]`.
  - **Snoozed:** List of all active local snoozes across workspaces with `[ Wake Now ]` and `[ Wake All ]`.
  - **General:** Refresh interval, motion preferences (respects macOS Reduce Motion automatically), and fast-follow AI provider opt-in & per-org privacy toggles (per [ai.md](./ai.md)).

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ ● ● ●                          Settings                                 │
│         [ Account ]   [ Ranking ]   [ Snoozed ]   [ General ]           │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                         │
│  Ranking Preset                                                         │
│    (•) Balanced    ( ) Unblock Team    ( ) Ship My PRs    ( ) Triage    │
│                                                                         │
│  Rule Signals                                                           │
│    [✓] Prioritize PR merge conflicts & failing CI checks                │
│    [✓] Prioritize Copilot sessions waiting for user / ready to review   │
│    [✓] Boost direct @mentions and review requests                       │
│    [✓] Include draft PRs (damped when no blockers exist)                │
│                                                                         │
│  Motion & Appearance                                                    │
│    [✓] Expressive snappy animations (~150–190 ms springs)               │
│    Automatically respects macOS System Settings › Reduce Motion.        │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## 4. Accessibility & Microcopy Standards

- **VoiceOver:** Every icon-only control (`[↻]`, `[⚙]`, `[☰ Log]`, `[✕]`) provides an explicit `accessibilityLabel` and `accessibilityHint` (e.g., `"Refresh workspace tasks"`, `"Toggle Activity Log sidebar"`).
- **Status announcements:** Fatal errors, action failures, and completed actions post polite `AccessibilityNotification.Announcement` messages so screen-reader users know when the Focus Card advances or an action fails.
- **Contrast & legibility:** Minimum WCAG AA (`4.5:1` body text, `3:1` large text and interactive outlines) in both Light and Dark Mode; never convey status by color alone (always pair color with an SF Symbol + text label).
- **Tone of voice:** Calm, direct, and honest—concise technical facts on errors (exact HTTP code and recovery action), with subtle playful warmth reserved for Onboarding and Inbox Zero.

---

## 5. Change Log

- **v1 (2026-12-06):** Initial living Design Specification covering window geometry, global keyboard shortcuts, all 14 screens (aligned with `AsyncState` `.initial` / `.loading` / `.success` / `.failure` and `ActionState`), accessibility rules, and microcopy standards.
