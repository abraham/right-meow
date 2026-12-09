# Static Website & Lightning-Talk Slideshow — Living Specification

> **Status:** Living Spec · v4
> **Scope:** Zero-dependency static HTML/CSS/JS slideshow website in `website/` showcasing Right Meow's features in a 5-minute lightning-talk format (12 slides × 25 seconds), plus monorepo CI/CD and GitHub Pages deployment contracts
> **Related:** [monorepo.md](./monorepo.md) · [design.md](./design.md) · [ui.md](./ui.md) · [ci-cd.md](./ci-cd.md)

---

## 1. Purpose & Core Principles

The Right Meow website serves dual duty as both the **project landing page** and a **5-minute lightning-talk slide deck** (12 focused slides, paced at **25 seconds per slide**).

### Non-Negotiable Principles
1. **Pure static HTML, CSS, and vanilla ES-module JavaScript:** Zero frameworks, zero bundlers, zero npm packages / `node_modules`, and zero external CDN requests (no third-party fonts, scripts, or trackers). Opens instantaneously online or offline from a static host or local file server.
2. **Strict 1-idea-per-slide / 5-minute budget:** The deck contains **12 slides** (capped at `≤ 20`), each designed around one clear idea to be spoken in **25 seconds** (~50–65 spoken words, scannable from the back of a room).
3. **Faithful to Right Meow's macOS craft:** Mirrors the native macOS aesthetic from [design.md](./design.md) and [ui.md](./ui.md) — system typography (`SF Pro` / `SF Mono`), crisp window chrome mockups built in pure HTML/CSS, light and dark mode support, snappy transitions, and `prefers-reduced-motion` compliance.
4. **Monorepo isolation:** Lives entirely inside `website/` per [monorepo.md](./monorepo.md), validates on `ubuntu-latest` in CI, and deploys to GitHub Pages without touching macOS builds or GitHub Releases.

---

## 2. Directory Structure

```text
website/
├── index.html              # Semantic 10-slide deck, navigation chrome, timer HUD, overview modal
├── styles/
│   ├── tokens.css          # Light/dark macOS color tokens, typography scale, spacing & motion vars
│   ├── deck.css            # Viewport slide stage, transitions, progress bar, HUD, responsive & print rules
│   └── visuals.css         # Pure HTML/CSS Right Meow window mockups (Focus Card, Streams, Activity Log, keycaps)
├── scripts/
│   ├── deck.js             # Keyboard/touch/button navigation, hash routing, overview grid, fullscreen, notes, copy-to-clipboard
│   ├── timer.js            # 30 s/slide + 5:00 talk pacing timer & optional Ignite-style auto-advance
│   └── lint.sh             # Self-resolving CI & local validator (slide count <= 10, ARIA, asset/link checks, zero CDN URLs, JS syntax)
└── assets/
    ├── favicon.svg         # `/\_/\` cat mark icon
    └── og-card.svg         # Social preview / metadata graphic
```

---

## 3. Slide Deck Blueprint (12 Slides · 25 s Each · 5:00 Total)

Every slide occupies one full viewport (`16:9` centered stage with fluid scaling), presents **one core idea**, pairs a **scannable visual** (pure HTML/CSS macOS mockup or diagram) with **≤ 3 short points**, and includes optional collapsible speaker notes (`N`).

| # | Window | Slide Title | Key Message & Visual |
| :-: | :-: | :--- | :--- |
| **1** | `0:00–0:25` | **Focus on One GitHub Task. Right Meow.** | **Hook & Problem:** Tabs, review pings, CI emails, and Copilot runs pull engineers in seven directions; Right Meow turns that noise into one clear next action. **Visual:** Scattered GitHub noise pills funneling into `/\_/\ ( o.o )` `1 Task on Stage`. |
| **2** | `0:25–0:50` | **One Task on Stage** | **First Focus Reveal:** Centered Focus Card (`740 pt` column) eliminates list anxiety—only `#1` commands attention, with top-3 explainable ranking badges and a subtle `Next Up` preview below. **Visual:** Pure CSS Focus Card mockup (`#248` + `Next Up: #255`). |
| **3** | `0:50–1:15` | **Explainable Prioritization** | **Deterministic Ranking:** Runs 5 concurrent GraphQL work searches plus REST notifications and Copilot tasks; deduplicates into canonical items; ranks failing CI, merge conflicts, waiting Copilot sessions, and stale reviews—with **focus pin & hysteresis** so `#1` never jumps while you type. **Visual:** 3-step pipeline (`Fetch 7 Feeds → Dedupe → Score & Pin`). |
| **4** | `1:15–1:40` | **Act Without Leaving the App** | **Keyboard-First Triage:** Comment (`C`), Approve (`A`) / Request Changes (`R`), Merge PR, Approve Pending Workflows (`W`), Close/Reopen with Undo, Mark Read (`M`), Open on GitHub (`O`), submit with `⌘↩`. **Visual:** Interactive keycap grid highlighting shortcut → action mappings. |
| **5** | `1:40–2:05` | **Snooze & Skip Without Losing Flow** | **Session Pacing:** Snooze (`S`) with smart presets and automatic `+15 pt` wake bumps; Skip (`→`) for this session only without losing track of work. **Visual:** Focused Snooze/Skip popover mockup. |
| **6** | `2:05–2:30` | **Instant Multi-Workspace Switching** | **Multi-Org Workspaces:** Switch `Personal` vs. individual GitHub Orgs (`⌘K`) with instant `< 10 ms` stale-while-revalidate SQLite reads. **Visual:** Focused Workspace Switcher popover mockup. |
| **7** | `2:30–2:55` | **Copilot Cloud Agent Built In** | **Delegate & Follow Through:** Assign issues to Copilot or start standalone repo tasks (`D`) with branch, optional model, and `.github/agents` custom-agent pickers; `15 s` active sync and auto-promotion when Copilot is waiting for your review. **Visual:** Copilot delegation sheet + `"Copilot waiting for you"` badge. |
| **8** | `2:55–3:20` | **Live PR Event Streams (SSE)** | **Real-Time Updates:** Watches up to 5 open PRs in the active workspace over GitHub Event Streams SSE with burst debouncing, idle watchdogs, and automatic sleep/lock/offline pause/resume. **Visual:** Accurate `EventStreamsPopover` watched-PR list (`● 5`, `Focused` badge). |
| **9** | `3:20–3:45` | **Calm Under Partial Outages** | **Async UX & Transparency:** Exhaustive 4-state UI (`initial`, `loading`, `success`, `failure`) keeps cached work usable behind non-blocking warnings, backed by a secret-redacted Activity Log sidebar (`⌘L`). **Visual:** Split Focus Card + Activity Log drawer. |
| **10** | `3:45–4:10` | **Zero Main-Thread Bloat** | **Swift 6 Concurrency:** Keeps networking, SQLite, Markdown parsing, and display snapshots strictly off `@MainActor` for `120 Hz` responsiveness (`< 2 ms` UI commits). **Visual:** Standalone two-lane threading diagram (`@MainActor` vs. `Background Actor Pool`). |
| **11** | `4:10–4:35` | **Private by Design** | **Security & Privacy:** Direct Mac-to-GitHub OAuth Device Flow, tokens solely in macOS Keychain, zero third-party servers, and strict SQLite cache & SSE socket wipe on sign-out. **Visual:** 3-card security lifecycle stack. |
| **12** | `4:35–5:00` | **Try It Right Meow** | **Call to Action:** Two-line Homebrew Cask install (`brew tap abraham/right-meow https://github.com/abraham/right-meow` + `brew install --cask abraham/right-meow/right-meow`) with `[ Copy ]`, macOS 26+ Apple Silicon note, GitHub link, `/\_/\` cat mark, and Replay button. |

### Slide Content Guardrails
- **Concise copy, zero bullet walls:** Each slide pairs a bold headline and one concise sentence with a single clear visual; deeper implementation details live in speaker notes (`N`).
- **Visual variety & honest chrome:** Alternate between split app screens, reversed popovers, and centered wide diagrams—reserve macOS window frames for actual app windows and use popover cards or frameless diagrams for popovers and conceptual visuals.
- **No screenshots required:** All UI illustrations are semantic HTML/CSS components in `styles/visuals.css` so they stay razor-sharp at 4K projector resolution, adapt automatically to light/dark mode, and weigh a few kilobytes.

---

## 4. Interactive Presentation & Pacing Engine (`scripts/`)

### 4.1 Slide Navigation (`deck.js`)
| Input | Action |
| :--- | :--- |
| `→`, `Space`, `PageDown`, `J` | Next slide |
| `←`, `PageUp`, `K` | Previous slide |
| `Home` / `End` | First slide (`1`) / Last slide (`10`) |
| `1`–`9`, `0` | Jump directly to slide `1`–`9` or `10` |
| `G` | Toggle 10-slide Overview Grid (click any thumbnail or press `Esc` to close) |
| `F` | Toggle browser Fullscreen API |
| `N` | Toggle collapsible Speaker Notes drawer (hidden by default; displays 30 s talking cues for the active slide) |
| `L` | Cycle/toggle color theme (`system` / `light` / `dark`, persisted in `localStorage`) |
| Touch swipe (`≥ 40 px` horizontal) | Next / previous slide on trackpad or mobile |
| On-screen HUD buttons | Previous, Next, Overview, Timer, Theme (auto-dim when mouse is idle in presentation mode) |

- **Deep-linking:** Active slide syncs with the URL hash (`#slide-1` … `#slide-10`) via `history.replaceState` and responds to `hashchange`, so browser back/forward and shared links land on the exact slide.
- **Focus & input safety:** Keyboard shortcuts ignore events when focus is inside an interactive text input or when modifier keys (`⌘`, `Ctrl`, `Alt`) are held, except `Shift+A`.
- **Copy-to-clipboard (Slide 10):** `[ Copy ]` button on the Homebrew install snippet uses `navigator.clipboard.writeText` with a `1.2 s` `[ ✓ Copied ]` feedback morph matching Right Meow's Screen 2 behavior.

### 4.2 Lightning-Talk Pacing Timer (`timer.js`)
Designed specifically for a **5-minute (300 s) lightning talk at 30 s/slide**:
- **`T`:** Toggle compact pacing HUD showing:
  - Per-slide countdown (`0:30` → `0:00`) + subtle thin progress bar across the bottom edge (`width = elapsed / 30s`).
  - Total talk timer (`0:00 / 5:00`) and slide indicator (`3 / 10`).
- **`P`:** Start / pause the timer.
- **`R`:** Reset current slide timer (`Shift+R` resets the full 5:00 talk timer).
- **`Shift+A`:** Toggle **Auto-Advance (Ignite mode)** — automatically advances to the next slide when the 30 s slide countdown reaches `0:00`, stopping cleanly on Slide 10 (never unexpectedly looping during Q&A).
- **Visual pacing cues (non-intrusive):**
  - `30 s → 6 s`: neutral accent bar.
  - `5 s → 1 s`: warm amber indicator (`warning`) signaling time to wrap the slide.
  - `0 s` (when Auto-Advance is off): subtle overtime indicator (`+0:04`) so the speaker sees drift without losing their slide.
- Uses `performance.now()` delta calculation (not naive `setInterval` tick counting) so the timer never drifts if a tab throttles.

---

## 5. Visual Design, Responsive Layout & Accessibility

### 5.1 Design Tokens (`styles/tokens.css`)
- **Typography:**
  - Display & body: `-apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", system-ui, sans-serif`
  - Monospace (shortcuts, CLI, timers, badges): `"SF Mono", ui-monospace, SFMono-Regular, Menlo, monospace`
  - Fluid projector-safe scale using `clamp()` so text remains crisp on both `1280×720` conference projectors and `5K` displays.
- **Themes:** Automatic `prefers-color-scheme: light | dark` with clean neutral surfaces, macOS window shadow/border tokens, and semantic accents mirroring Right Meow's [Theme.swift](../macos/Sources/UI/DesignSystem/Theme.swift) (`accent`, `success`, `warning`, `blocker`).
- **Motion:** Fast, snappy `~180 ms` cubic-bezier slide transitions; completely disabled under `@media (prefers-reduced-motion: reduce)` (instant swap).

### 5.2 Responsive & Print / PDF Support
- **Desktop / Projector (`≥ 900 px`):** Centered `16:9` slide stage (`max-width: 1200 px`) with generous breathing room.
- **Tablet / Mobile (`< 900 px`):** Stacks mockup below copy cleanly with vertical scroll fallback if needed, keeping swipe & tap navigation accessible.
- **Print / PDF (`@media print`):** Hides navigation chrome, timer HUD, and speaker notes; renders every `<section class="slide">` as one clean landscape page (`break-after: page`) for instant PDF handout export.

### 5.3 Accessibility (WCAG AA)
- Landmark structure: `<header>` (minimal deck title + slide counter), `<main aria-roledescription="carousel" aria-label="Right Meow feature slideshow">`, each slide as `<section id="slide-N" aria-roledescription="slide" aria-label="Slide N of 10: ...">`.
- Inactive slides receive `inert` and `aria-hidden="true"` so keyboard focus and screen readers stay strictly inside the active slide.
- Polite `aria-live="polite"` visually hidden region announces `"Slide N of 10: <Title>"` on navigation.
- Minimum `4.5:1` contrast for all body text and `3:1` for UI chrome/badges in both light and dark modes; visible `:focus-visible` outlines on all controls.

---

## 6. Monorepo, CI/CD & Deployment Integration

Per [monorepo.md](./monorepo.md):

### 6.1 Root `Makefile` Targets
```makefile
website-dev:
	python3 -m http.server 8000 --directory website

website-lint:
	./website/scripts/lint.sh
```
Root `lint` appends `website-lint` (zero-install bash/python/node check).

### 6.2 Validation Script (`website/scripts/lint.sh`)
Self-resolving script (`WEBSITE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"`) running on both macOS and `ubuntu-latest` with zero npm installs:
1. **Slide count guard:** Asserts `1 <= slide_count <= 20` (`data-slide` sections in `website/index.html`) and sequential IDs `slide-1` … `slide-N`.
2. **HTML & ARIA sanity:** Verifies `<!DOCTYPE html>`, `<title>`, `<main>`, every slide has `aria-roledescription="slide"` and an `aria-label`, and every local `href`/`src` asset reference resolves to an existing file under `website/`.
3. **Zero external runtime dependencies:** Fails if `index.html`, `styles/*.css`, or `scripts/*.js` reference external scripts, stylesheets, fonts, imports, or CDN trackers (external `<a href="https://github.com/...">` links are allowed).
4. **JavaScript syntax check:** Runs `node --check website/scripts/*.js` when `node` is available (always available on `ubuntu-latest` CI runners).

### 6.3 CI Integration (`.github/workflows/ci.yml`)
- Extend the existing `changes` job to also emit `website` (`true` on `push`/`merge_group`, or on `pull_request` when any changed file matches `^(website/|\.github/workflows/(ci|website)\.yml$)`).
- Add a `website-ci` job on `ubuntu-latest` (`permissions: { contents: read }`, `if: ${{ needs.changes.outputs.website == 'true' }}`) running `./website/scripts/lint.sh`.
- Add `website-ci` to `ci-required.needs`.

### 6.4 Deployment (`.github/workflows/website.yml`)
- Triggered on `push` to `main` with `paths: ['website/**', '.github/workflows/website.yml']` and `workflow_dispatch`.
- Top-level `permissions: { contents: read }`; deploy job declares only `pages: write` and `id-token: write` with `concurrency: { group: deploy-website, cancel-in-progress: false }`.
- Validates via `./website/scripts/lint.sh`, stages only the deployable static assets (`index.html`, `styles/`, `scripts/*.js`, `assets/`), and publishes via locked `actions/upload-pages-artifact` and `actions/deploy-pages` (all pinned in `.github/workflows/actions.lock`).
- Never creates GitHub Releases or tags so macOS Homebrew Cask `livecheck` remains unaffected.

---

## 7. Verification Standards

1. **Automated (`./website/scripts/lint.sh`):** Slide count `≤ 10`, valid HTML/ARIA landmarks, all relative asset paths resolve, zero external runtime CDNs, valid JS syntax.
2. **Interactive & timing verification:**
   - All 10 slides render cleanly at `1280×720` (projector), `1440×900` (laptop), and `390×844` (mobile) in both light and dark modes.
   - Keyboard navigation (`←`/`→`, `Space`, `1`–`0`, `G`, `N`, `T`, `P`, `Shift+A`, `L`, `Esc`) and `#slide-N` URL deep-linking work without console errors.
   - Pacing timer accurately counts down `0:30` per slide (`5:00` total) and advances on `0:00` in Auto-Advance mode, stopping at Slide 10.
   - `prefers-reduced-motion: reduce` disables slide transitions; `@media print` paginates cleanly to 10 landscape pages.
3. **CI isolation:** A `website/`-only PR skips `swift-lint` and `build-and-test`, runs `website-ci` + `lint`, and passes `ci-required`.

---

## 8. Change Log

- **v4 (2026-12-09):** Fix progression logic into a cohesive 12-slide × 25 s (5:00) deck: untangle Slide 1 hook/problem funnel from Slide 2's Focus Stage reveal, split Snooze/Skip from Workspaces, split Swift 6 concurrency from Keychain privacy, remove mismatched eyebrow numbers, and apply accuracy fixes.
- **v3 (2026-12-09):** Remove all npm/Node package dependencies (registry blocked in local environment); implement zero-dependency static HTML/CSS/vanilla ES-module JS directly in `website/` with pure-Python/bash validation and staged GitHub Pages deployment.
- **v2 (2026-12-09):** Allow project-local Node dependencies and an optional lightweight SSG, require Prettier formatting, and define reproducible npm installs, generated-output validation, and deployment from `website/dist/`.
- **v1 (2026-12-09):** Initial living specification defining the zero-dependency static HTML/CSS/JS slideshow website in `website/` (10-slide × 30 s lightning-talk deck, pacing timer & Ignite auto-advance, accessibility/print contracts, validation script, and GitHub Pages CI/CD integration).
