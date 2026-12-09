# Static Website & Lightning-Talk Slideshow — Living Specification

> **Status:** Living Spec · v2
> **Scope:** Static HTML/CSS/JS slideshow website in `website/`, with Node-based tooling and Prettier, showcasing Right Meow's features in a 5-minute lightning-talk format (10 slides × 30 seconds), plus monorepo CI/CD and GitHub Pages deployment contracts
> **Related:** [monorepo.md](./monorepo.md) · [design.md](./design.md) · [ui.md](./ui.md) · [ci-cd.md](./ci-cd.md)

---

## 1. Purpose & Core Principles

The Right Meow website serves dual duty as both the **project landing page** and a **5-minute lightning-talk slide deck** (strictly capped at **10 slides**, paced at **30 seconds per slide**).

### Non-Negotiable Principles
1. **Static output, lightweight tooling:** Ships static HTML, CSS, and vanilla ES-module JavaScript with no server runtime or external CDN requests (no third-party fonts, scripts, or trackers). Node dependencies and build tools are allowed inside `website/`; use a lightweight static site generator (SSG) if it meaningfully simplifies authoring or reuse, without introducing an unnecessary client-side framework. Prettier is required for source formatting. The built site works online or offline from a static host or local file server.
2. **Strict 10-slide / 5-minute budget:** The deck contains **at most 10 slides**, each designed to be read and spoken in **30 seconds** (~60–75 spoken words, scannable from the back of a room).
3. **Faithful to Right Meow's macOS craft:** Mirrors the native macOS aesthetic from [design.md](./design.md) and [ui.md](./ui.md) — system typography (`SF Pro` / `SF Mono`), crisp window chrome mockups built in pure HTML/CSS, light and dark mode support, snappy transitions, and `prefers-reduced-motion` compliance.
4. **Monorepo isolation:** Lives entirely inside `website/` per [monorepo.md](./monorepo.md), validates on `ubuntu-latest` in CI, and deploys to GitHub Pages without touching macOS builds or GitHub Releases.

---

## 2. Directory Structure

```text
website/
├── package.json            # Project-local tooling; dev, build, lint, format, format:check scripts
├── package-lock.json       # Committed dependency lockfile; reproducible installs with npm ci
├── .prettierrc.json        # Prettier formatting rules
├── .prettierignore         # Excludes generated output, dependencies, and lockfile
├── .gitignore             # node_modules/, dist/, and any tool-specific caches
├── src/
│   ├── index.html          # Semantic deck source (or equivalent lightweight SSG templates)
│   ├── styles/
│   │   ├── tokens.css      # Light/dark macOS color tokens, typography scale, spacing & motion vars
│   │   ├── deck.css        # Viewport stage, transitions, progress bar, HUD, responsive & print rules
│   │   └── visuals.css     # Pure HTML/CSS Right Meow window mockups
│   ├── scripts/
│   │   ├── deck.js         # Navigation, hash routing, overview, fullscreen, notes, clipboard
│   │   └── timer.js        # 30 s/slide + 5:00 pacing timer & optional Ignite auto-advance
│   └── assets/
│       ├── favicon.svg     # `/\_/\` cat mark icon
│       └── og-card.svg     # Social preview / metadata graphic
├── scripts/
│   └── lint.sh             # Self-resolving entry point for formatting, build, and output validation
└── dist/                   # Generated deployable static site; ignored by Git
```

Source layout may adapt to the selected SSG, if any; `website/dist/` remains the deployment contract. Keep all manifests, dependencies (`node_modules/`), and tool configuration inside `website/`, not at the repository root.

---

## 3. Slide Deck Blueprint (10 Slides · 30 s Each · 5:00 Total)

Every slide occupies one full viewport (`16:9` centered stage with fluid scaling), presents **one core idea**, pairs a **scannable visual** (pure HTML/CSS macOS mockup or diagram) with **≤ 3 short points**, and includes optional collapsible speaker notes (`N`).

| # | Window | Slide Title | Key Message & Visual |
| :-: | :-: | :--- | :--- |
| **1** | `0:00–0:30` | **Focus on One GitHub Task. Right Meow.** | **Hook:** GitHub tabs, review pings, CI emails, and Copilot runs scatter attention. Introduces Right Meow—a native macOS Swift 6 + SwiftUI app that surfaces the single best GitHub task to act on next. **Visual:** Minimal `/\_/\` cat mark + clean hero macOS window frame. |
| **2** | `0:30–1:00` | **One Task on Stage** | **Single-Task Focus Stage:** Centered Focus Card (`740 pt` column) eliminates list anxiety—only `#1` commands attention, with a subtle `Next Up` preview below and top-3 explainable ranking badges right on the card. **Visual:** Pure CSS Focus Card mockup with PR status, diff stats, and reason pills. |
| **3** | `1:00–1:30` | **Explainable Prioritization** | **Deterministic Ranking:** Pulls authored/assigned PRs, review requests, issues, mentions, notifications, and Copilot tasks; deduplicates into canonical items; ranks failing CI, merge conflicts, waiting Copilot sessions, and stale reviews—with **focus pin & hysteresis** so `#1` never jumps while you type. **Visual:** Horizontal 3-step pipeline diagram (`Fetch 6 Slices → Dedupe → Score & Pin`). |
| **4** | `1:30–2:00` | **Act Without Leaving the App** | **Keyboard-First Triage:** Comment (`C`), Approve (`A`) / Request Changes (`R`), Merge PR, Approve Pending Workflows (`W`), Close/Reopen with Undo, Mark Read (`M`), Open on GitHub (`O`), submit with `⌘↩`—write-through cache advances straight to `#2`. **Visual:** Interactive keycap row highlighting shortcut → action mappings. |
| **5** | `2:00–2:30` | **Workspaces, Snooze & Skip** | **Flow Control:** Switch `Personal` vs. GitHub Orgs (`⌘K`) with instant `< 10 ms` stale-while-revalidate SQLite reads; Snooze (`S`) with smart presets and automatic wake bumps; Skip (`→`) for the current session without losing work. **Visual:** Workspace Switcher + Snooze popover mockup. |
| **6** | `2:30–3:00` | **Copilot Cloud Agent Built In** | **Delegate & Follow Through:** Assign issues to Copilot or start standalone repo tasks (`D`) with branch, model, and `.github/agents` custom-agent pickers; fast `15 s` polling while runs are active and automatic promotion when Copilot is waiting for your review. **Visual:** Copilot delegation sheet + `"Copilot waiting for you"` badge mockup. |
| **7** | `3:00–3:30` | **Live PR Event Streams (SSE)** | **Real-Time Updates:** Watches up to 5 open PRs in the active workspace over GitHub Event Streams SSE for reviews, check suites, conflicts, pushes, and merges—with burst debouncing, idle watchdogs, and automatic pause/resume on macOS sleep, lock, and offline transitions. **Visual:** Toolbar live-stream indicator (`● 5`) + Event Streams popover mockup. |
| **8** | `3:30–4:00` | **Calm Under Partial Outages** | **First-Class Async UX & Transparency:** Exhaustive 4-state UI (`initial`, `loading`, `success`, `failure`) keeps cached work usable behind non-blocking warnings when a source is rate-limited or SSO-gated, backed by a secret-redacted Activity Log sidebar (`⌘L`). **Visual:** Split Focus Card + translucent Activity Log drawer showing traced HTTP/SSE entries. |
| **9** | `4:00–4:30` | **Native macOS Craft & Privacy** | **Zero Main-Thread Bloat:** Swift 6 strict concurrency keeps networking, SQLite, Markdown parsing, and snapshot formatting strictly off `@MainActor` for 120 Hz responsiveness. OAuth Device Flow tokens stay solely in macOS Keychain with strict cache wiping on sign-out or account switch. **Visual:** Two-lane threading diagram (`@MainActor Render Lane` vs. `Background Actor Pool`). |
| **10** | `4:30–5:00` | **Try It Right Meow** | **Call to Action:** Two-line Homebrew Cask install with one-click copy button, macOS 26+ Apple Silicon note, link to `github.com/abraham/right-meow`, and subtle replay/restart button. **Visual:** Terminal install card (`brew tap` + `brew install --cask`) + GitHub link. |

### Slide Content Guardrails
- **Word budget:** Target `≤ 45` visible body words per slide (excluding code/UI mockup labels) so slides support a 30-second spoken track instead of becoming a wall of text.
- **One primary focal visual per slide:** Avoid multi-column text grids; pair concise headline + ≤ 3 short points with a single crisp CSS visual.
- **No screenshots required:** All UI illustrations are semantic HTML/CSS components in `src/styles/visuals.css` so they stay razor-sharp at 4K projector resolution, adapt automatically to light/dark mode, and weigh a few kilobytes.

---

## 4. Interactive Presentation & Pacing Engine (`src/scripts/`)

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

### 5.1 Design Tokens (`src/styles/tokens.css`)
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
	npm --prefix website run dev

website-build:
	npm --prefix website run build

website-lint:
	./website/scripts/lint.sh

website-format:
	npm --prefix website run format
```
Install website dependencies with `npm --prefix website ci` before running these targets. Root `lint` appends `website-lint`; macOS-only targets do not require Node or website dependencies.

### 6.2 Tooling & Validation (`website/package.json`, `website/scripts/lint.sh`)
- **Package scripts:** `dev` serves the site locally; `build` generates a complete static site in `dist/`; `format` runs `prettier --write .`; `format:check` runs `prettier --check .`; `lint` runs the validation entry point below.
- **Formatting:** Pin Prettier through the manifest and lockfile. Check authored HTML/templates, CSS, JavaScript, JSON, and any project documentation; ignore `dist/`, `node_modules/`, tool caches, and the generated lockfile. If an SSG uses a template syntax Prettier does not support natively, include its compatible formatter plugin.
- **Dependencies:** Commit `package-lock.json`, ignore `node_modules/` and generated output, and register the npm ecosystem at `/website` in `.github/dependabot.yml`.

Self-resolving script (`WEBSITE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"`) running on both macOS and `ubuntu-latest` after `npm ci`:
1. **Formatting & build:** Runs `format:check` and `build` from the website root, failing on formatting or build errors before validating the generated site.
2. **Slide count guard:** Asserts `1 <= slide_count <= 10` (`data-slide` sections in `website/dist/index.html`) and sequential IDs `slide-1` … `slide-N`.
3. **HTML & ARIA sanity:** Verifies `<!DOCTYPE html>`, `<title>`, `<main>`, every slide has `aria-roledescription="slide"` and an `aria-label`, and every local `href`/`src` asset reference resolves within `website/dist/`, including the configured GitHub Pages base path.
4. **Zero external runtime dependencies:** Checks generated HTML, CSS, and JavaScript for external scripts, stylesheets, fonts, imports, and trackers (external `<a href="https://github.com/...">` links are allowed). Build-time npm dependencies are permitted but must not require a runtime CDN.
5. **JavaScript syntax check:** Runs `node --check` on each generated JavaScript file; Node is a required website development and CI tool.

### 6.3 CI Integration (`.github/workflows/ci.yml`)
- Extend the existing `changes` job to also emit `website` (`true` on `push`/`merge_group`, or on `pull_request` when any changed file matches `^(website/|\.github/workflows/(ci|website)\.yml$)`).
- Add a `website-ci` job on `ubuntu-latest` (`permissions: { contents: read }`, `if: ${{ needs.changes.outputs.website == 'true' }}`) that sets up a supported Node LTS version, installs dependencies with `npm --prefix website ci`, and runs `./website/scripts/lint.sh`. Key npm caching on `website/package-lock.json`.
- Add `website-ci` to `ci-required.needs`.

### 6.4 Deployment (`.github/workflows/website.yml`)
- Triggered on `push` to `main` with `paths: ['website/**', '.github/workflows/website.yml']` and `workflow_dispatch`.
- Top-level `permissions: { contents: read }`; deploy job declares only `pages: write` and `id-token: write` with `concurrency: { group: deploy-website, cancel-in-progress: false }`.
- Sets up the same Node LTS version as CI, runs `npm --prefix website ci`, and validates/builds via `./website/scripts/lint.sh` with asset URLs configured for the GitHub Pages base path.
- Uses locked `actions/setup-node`, `actions/configure-pages`, `actions/upload-pages-artifact` (`path: website/dist`), and `actions/deploy-pages` (all pinned in `.github/workflows/actions.lock`).
- Never creates GitHub Releases or tags so macOS Homebrew Cask `livecheck` remains unaffected.

---

## 7. Verification Standards

1. **Automated (`./website/scripts/lint.sh`, after `npm --prefix website ci`):** Prettier check, successful static build, slide count `≤ 10`, valid HTML/ARIA landmarks, all generated asset paths resolve under the configured Pages base path, zero external runtime CDNs, valid JS syntax. Only `website/dist/` is deployed.
2. **Interactive & timing verification:**
   - All 10 slides render cleanly at `1280×720` (projector), `1440×900` (laptop), and `390×844` (mobile) in both light and dark modes.
   - Keyboard navigation (`←`/`→`, `Space`, `1`–`0`, `G`, `N`, `T`, `P`, `Shift+A`, `L`, `Esc`) and `#slide-N` URL deep-linking work without console errors.
   - Pacing timer accurately counts down `0:30` per slide (`5:00` total) and advances on `0:00` in Auto-Advance mode, stopping at Slide 10.
   - `prefers-reduced-motion: reduce` disables slide transitions; `@media print` paginates cleanly to 10 landscape pages.
3. **CI isolation:** A `website/`-only PR skips `swift-lint` and `build-and-test`, runs `website-ci` + `lint`, and passes `ci-required`.

---

## 8. Change Log

- **v2 (2026-12-09):** Allow project-local Node dependencies and an optional lightweight SSG, require Prettier formatting, and define reproducible npm installs, generated-output validation, and deployment from `website/dist/`.
- **v1 (2026-12-09):** Initial living specification defining the zero-dependency static HTML/CSS/JS slideshow website in `website/` (10-slide × 30 s lightning-talk deck, pacing timer & Ignite auto-advance, accessibility/print contracts, validation script, and GitHub Pages CI/CD integration).
