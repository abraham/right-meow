# Static Website & Lightning-Talk Slideshow — Living Specification

> **Status:** Living Spec · v6
> **Scope:** Astro (`output: 'static'`) static-site lightning-talk slideshow website in `website/` showcasing Right Meow's features in a 5-minute lightning-talk format (13 slides × 23 seconds), plus Node/Prettier tooling, built-output validation, and monorepo CI/CD + GitHub Pages deployment contracts
> **Related:** [monorepo.md](./monorepo.md) · [design.md](./design.md) · [ui.md](./ui.md) · [ci-cd.md](./ci-cd.md)

---

## 1. Purpose & Core Principles

The Right Meow website serves dual duty as both the **project landing page** and a **5-minute lightning-talk slide deck** (13 focused single-idea slides, paced at **23 seconds per slide**).

### Non-Negotiable Principles
1. **Astro static-first output (`output: 'static'`):** Built with **Astro** from modular `.astro` layouts and slide components, standard CSS, and minimal vanilla TypeScript client scripts compiled into pure static HTML/CSS/JS under `website/dist/`. Zero client-side UI framework hydration (no React/Vue/Svelte runtime) and zero external runtime CDN requests (no third-party fonts, scripts, or trackers). The built output opens instantaneously from GitHub Pages or any static host.
2. **Strict 1-idea-per-slide / 5-minute budget:** The deck contains **13 slides** (capped at `≤ 20`), each designed around one clear idea to be spoken in **23 seconds** (~40–55 spoken words, scannable from the back of a room).
3. **Faithful to Right Meow's macOS craft:** Mirrors the native macOS aesthetic from [design.md](./design.md) and [ui.md](./ui.md) — system typography (`SF Pro` / `SF Mono`), crisp window chrome mockups built in semantic HTML/CSS, light and dark mode support with adaptive white-on-black / black-on-white ASCII cat logos, snappy transitions, and `prefers-reduced-motion` compliance.
4. **Monorepo isolation & reproducible toolchain:** All Node/Astro manifests (`package.json`, `package-lock.json`, `astro.config.mjs`, `tsconfig.json`, Prettier config, and `website/.gitignore`) live strictly inside `website/` per [monorepo.md](./monorepo.md). `website/package.json` `engines.node` is the single source of truth for the Node.js major version (no `.nvmrc` or `.node-version`), Prettier is pinned to exact versions, `npm start` launches the local Astro dev server, and CI validates and deploys on `ubuntu-latest` without touching macOS builds or GitHub Releases.

---

## 2. Directory Structure & Toolchain

```text
website/
├── astro.config.mjs                # Static output (`output: 'static'`), GitHub Pages `site` & `base` config
├── package.json                    # `engines.node: "26"`, Astro + pinned Prettier, standard scripts (`start`, `build`, `check`, `format`, `format:check`, `lint`)
├── package-lock.json               # Committed lockfile for reproducible `npm ci`
├── tsconfig.json                   # Extends `astro/tsconfigs/strict`
├── .prettierrc.json                # `singleQuote: true`, `printWidth: 120`, `prettier-plugin-astro`
├── .prettierignore                 # Ignores committed generated files (`package-lock.json`)
├── .gitignore                      # Ignores `node_modules/`, `dist/`, `.astro/`
├── public/
│   └── assets/
│       ├── favicon.svg             # Adaptive light/dark `/\_/\` ASCII cat favicon
│       ├── logo-white-on-black.svg # Square white-on-black ASCII cat logo (light theme header)
│       ├── logo-black-on-white.svg # Square black-on-white ASCII cat logo (dark theme header)
│       └── og-card.svg             # Social preview / Open Graph graphic
├── src/
│   ├── layouts/
│   │   └── DeckLayout.astro        # Document shell (`<!doctype html>`, meta/OG tags, styles, chrome, client scripts)
│   ├── components/
│   │   ├── DeckPage.astro          # Shared full-deck page shell accepting `initialSlide` (pre-renders active slide & title per route)
│   │   ├── Slide.astro             # Reusable slide `<section>` wrapper (`id`, `data-slide`, ARIA attrs, `inert`, speaker notes slot)
│   │   ├── Topbar.astro            # Brand lockup (theme-switching ASCII cat logo), deck tag, slide counter
│   │   ├── PresentationHud.astro   # Bottom controls, pacing timer panel, speaker notes drawer, overview modal
│   │   └── slides/                 # Focused per-slide `.astro` components (`Slide01Hero.astro` … `Slide13Install.astro`)
│   ├── data/
│   │   └── slides.ts               # Base-aware URL helpers (`normalizeBase`, `slideHref`, `assetHref`)
│   ├── styles/
│   │   ├── tokens.css              # Light/dark macOS color tokens, typography scale, spacing & motion vars
│   │   ├── deck.css                # Viewport slide stage, transitions, progress bar, HUD, responsive & print rules
│   │   └── visuals.css             # Pure HTML/CSS Right Meow window mockups (Focus Card, Streams, Activity Log, keycaps)
│   ├── scripts/
│   │   ├── events.ts               # Typed deck/timer CustomEvent contracts
│   │   ├── deck.ts                 # Keyboard/touch/button navigation, path routing (`pushState`/`popstate`), overview grid, fullscreen, notes, theme toggle, copy-to-clipboard
│   │   └── timer.ts                # 23 s/slide + 5:00 talk pacing timer & optional Ignite-style auto-advance
│   └── pages/
│       ├── index.astro             # Root route (`/`) pre-rendering Slide 1 via `DeckPage`
│       └── [slide].astro           # Static `getStaticPaths()` routes (`/1` … `/13`) pre-rendering each slide via `DeckPage`
└── scripts/
    └── lint.sh                     # Self-resolving CI & local validator (`format:check`, `astro check`, `astro build`, and built `dist/` checks)
```

### 2.1 `website/package.json` Contract
- **Node version:** `"engines": { "node": "26" }` (newest Node.js LTS bare major; single source of truth read by CI via `actions/setup-node` `node-version-file: website/package.json`). Do not add `.nvmrc` or `.node-version`.
- **Dependencies:**
  - `astro` (runtime/build static site generator; no client UI framework integrations such as React/Vue/Svelte).
  - `@astrojs/check` and `typescript` for `astro check`.
  - `prettier` and `prettier-plugin-astro` pinned to exact versions (`--save-exact`) in `devDependencies`.
- **Scripts:**
  ```json
  {
    "scripts": {
      "start": "astro dev",
      "build": "astro build",
      "preview": "astro preview",
      "check": "astro check",
      "format": "prettier --write .",
      "format:check": "prettier --check .",
      "lint": "./scripts/lint.sh"
    }
  }
  ```

### 2.2 `website/astro.config.mjs` Contract
- Explicitly configures `output: 'static'` so Astro emits a pure static bundle into `website/dist/`.
- Configures `site` (GitHub Pages origin) and `base` (configurable via environment variables such as `ASTRO_SITE` / `ASTRO_BASE` with safe defaults for local dev and GitHub Pages project hosting) so all internal asset links (`./assets/...` or `import.meta.env.BASE_URL`) resolve reliably both locally and on GitHub Pages.
- Keeps `trailingSlash` and asset bundling clean with zero external font/script injections.

### 2.3 Formatting (`website/.prettierrc.json` & `website/.prettierignore`)
```json
{
  "singleQuote": true,
  "printWidth": 120,
  "plugins": ["prettier-plugin-astro"],
  "overrides": [
    {
      "files": "*.astro",
      "options": {
        "parser": "astro"
      }
    }
  ]
}
```
`website/.prettierignore` lists `package-lock.json` (Prettier 3 automatically respects `.gitignore` entries such as `node_modules/`, `dist/`, and `.astro/`).

---

## 3. Slide Deck Blueprint (13 Slides · 23 s Each · 5:00 Total)

Every slide occupies one full viewport (`16:9` centered stage with fluid scaling), presents **one single idea**, pairs a concise headline and one short sentence with a focused visual, and includes optional collapsible speaker notes (`N`).

Each slide lives in its own focused `.astro` component under `src/components/slides/` and wraps its content in `Slide.astro`, which derives sequential `id="slide-N"`, `data-slide="N"`, `data-window`, `aria-roledescription="slide"`, `aria-label="Slide N of 13: <Title>"`, and initial `aria-hidden` / `inert` attributes from the ordered slide list in `src/pages/index.astro`.

| # | Window | Slide Title | Key Message & Visual |
| :-: | :-: | :--- | :--- |
| **1** | `0:00–0:23` | **Focus on One GitHub Task. Right Meow.** | **Title Hook:** Clean centered opener with `/\_/\ ( o.o )` cat mark, Native macOS Swift 6 + SwiftUI badge, and Homebrew CTA. |
| **2** | `0:23–0:46` | **GitHub Scatters Your Day** | **The Problem:** Reviews, failing CI, mentions, notifications, and Copilot runs pull engineers in seven directions. **Visual:** Noise pills funneling into `1 Task on Stage`. |
| **3** | `0:46–1:09` | **One Task on Stage** | **First Focus Reveal:** Only `#1` commands the screen with status, diff, and top-3 reasons. **Visual:** macOS Focus Card window (`#248` + `Next Up: #255`). |
| **4** | `1:09–1:32` | **Explainable Prioritization** | **Deterministic Ranking:** 7 GitHub feeds merge into one transparent queue; `#1` never jumps while you type. **Visual:** Wide centered 3-step pipeline (`Fetch 7 Feeds → Dedupe → Score & Pin`) + Top Boosts. |
| **5** | `1:32–1:55` | **What Rises to #1** | **Prioritized States:** Actionable blockers (Copilot waiting `+95`, merge conflicts `+90`, workflow approvals `+88`, failing CI `+85`, changes requested `+80`, direct reviews `+75`, ready to merge `+62`) rise above dampened drafts, blocked/parked items, and bots. **Visual:** Reversed layout with ranked states ladder card. |
| **6** | `1:55–2:18` | **Act Without Leaving the App** | **Keyboard-First Triage:** Comment, review, merge, approve CI, or close with undo, then hit `⌘↩` to advance to `#2`. **Visual:** Interactive keycap grid. |
| **7** | `2:18–2:41` | **Snooze & Skip Without Losing Flow** | **Session Pacing:** `S` defers with smart presets + wake boosts; `→` skips for this session only. **Visual:** Reversed layout with clean Snooze/Skip popover. |
| **8** | `2:41–3:04` | **Delegate in One Sheet** | **Copilot Delegation:** `D` assigns issues or starts repo tasks with branch, optional model, and `.github/agents` custom-agent pickers. **Visual:** Clean macOS delegation sheet. |
| **9** | `3:04–3:27` | **Pulled Back When Copilot Needs You** | **Follow Through:** `15 s` active sync promotes Copilot PRs straight to `#1` when waiting for review. **Visual:** Reversed layout with `15 s` badge + `"Copilot waiting for you"` + Focus Card. |
| **10** | `3:27–3:50` | **Live PR Event Streams** | **Real-Time Updates:** Watches top 5 open PRs in real time and auto-pauses on sleep, lock, or offline. **Visual:** Real `EventStreamsPopover` card (`● 5 / 5`, `Focused` badge). |
| **11** | `3:50–4:13` | **Transparent Activity Log** | **Transparency:** `⌘L` inspects every GraphQL, REST, and SSE call with secrets redacted automatically. **Visual:** Clean Activity Log drawer card. |
| **12** | `4:13–4:36` | **Instant Multi-Workspace Switching** | **Multi-Org Workspaces:** `⌘K` flips between `Personal` and GitHub Orgs in `< 10 ms`. **Visual:** Reversed layout with `< 10 ms` stat badge + Workspace Switcher popover. |
| **13** | `4:36–5:00` | **Try It Right Meow** | **Call to Action:** Accurate two-line Homebrew Cask install with `[ Copy ]`, macOS 26+ Apple Silicon note, GitHub link, `/\_/\` mark, and Replay button. |

### Slide Content Guardrails
- **Concise copy, zero bullet walls:** Each slide pairs a bold headline and one concise sentence with a single clear visual; deeper implementation details live in speaker notes (`N`).
- **Visual variety & honest chrome:** Alternate between split app screens, reversed popovers, and centered wide diagrams—reserve macOS window frames for actual app windows and use popover cards or frameless diagrams for popovers and conceptual visuals.
- **No screenshots required:** All UI illustrations are semantic HTML/CSS components styled in `src/styles/visuals.css` (or scoped Astro styles) so they stay razor-sharp at 4K projector resolution, adapt automatically to light/dark mode, and weigh a few kilobytes.

---

## 4. Interactive Presentation & Pacing Engine (`src/scripts/`)

Client interactivity is authored as strict TypeScript ES modules (`src/scripts/deck.ts` and `src/scripts/timer.ts`) imported via Astro `<script>` tags inside `DeckLayout.astro`. Astro bundles and minifies them into static browser ES modules under `dist/_astro/` with zero runtime framework overhead.

### 4.1 Slide Navigation (`src/scripts/deck.ts`)
| Input | Action |
| :--- | :--- |
| `→`, `Space`, `PageDown`, `J` | Next slide |
| `←`, `PageUp`, `K` | Previous slide |
| `Home` / `End` | First slide (`1`) / Last slide (`13`) |
| `1`–`9`, `0` | Jump directly to slide `1`–`9` or `10` |
| `G` | Toggle 13-slide Overview Grid (click any thumbnail or press `Esc` to close) |
| `F` | Toggle browser Fullscreen API |
| `N` | Toggle collapsible Speaker Notes drawer (hidden by default; displays 23 s talking cues for the active slide) |
| `L` | Cycle/toggle color theme (`system` / `light` / `dark`, persisted in `localStorage`) |
| Touch swipe (`≥ 40 px` horizontal) | Next / previous slide on trackpad or mobile |
| On-screen HUD buttons | Previous, Next, Overview, Timer, Notes, Theme, Fullscreen (auto-dim when mouse is idle in presentation mode) |

- **Path-based deep-linking:** Each slide is pre-rendered as a static Astro route (`/` for Slide 1; `/2` … `/13` for Slides 2–13, plus `/1` normalizing to `/`). Active slide navigation updates the URL path via `history.pushState` and responds to `popstate` so browser back/forward and shared links land directly on the right slide with HTTP 200 and zero URL fragments (`#slide-N`). Legacy `#slide-N` hashes normalize cleanly to `/N` on load via `history.replaceState`.
- **Focus & input safety:** Keyboard shortcuts ignore events when focus is inside an interactive text input or when modifier keys (`⌘`, `Ctrl`, `Alt`) are held, except `Shift+A` and `Shift+R`.
- **Copy-to-clipboard (Slide 13):** `[ Copy ]` button on the Homebrew install snippet uses `navigator.clipboard.writeText` with a `1.2 s` `[ ✓ Copied ]` feedback morph matching Right Meow's Screen 2 behavior.

### 4.2 Lightning-Talk Pacing Timer (`src/scripts/timer.ts`)
Designed specifically for a **5-minute (300 s) lightning talk at 23 s/slide** across 13 slides:
- **`T`:** Toggle compact pacing HUD showing:
  - Per-slide countdown (`0:23` → `0:00`) + subtle thin progress bar across the bottom edge (`width = elapsed / 23s`).
  - Total talk timer (`0:00 / 5:00`) and slide indicator (`3 / 13`).
- **`P`:** Start / pause the timer.
- **`R`:** Reset current slide timer (`Shift+R` resets the full 5:00 talk timer).
- **`Shift+A`:** Toggle **Auto-Advance (Ignite mode)** — automatically advances to the next slide when the 23 s slide countdown reaches `0:00`, stopping cleanly on Slide 13 (never unexpectedly looping during Q&A).
- **Visual pacing cues (non-intrusive):**
  - `23 s → 6 s`: neutral accent bar.
  - `5 s → 1 s`: warm amber indicator (`warning`) signaling time to wrap the slide.
  - `0 s` (when Auto-Advance is off): subtle overtime indicator (`+0:04`) so the speaker sees drift without losing their slide.
- Uses `performance.now()` delta calculation (not naive `setInterval` tick counting) so the timer never drifts if a tab throttles.

---

## 5. Visual Design, Responsive Layout & Accessibility

### 5.1 Design Tokens & Brand Assets (`src/styles/tokens.css`, `public/assets/`)
- **Typography:**
  - Display & body: `-apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", system-ui, sans-serif`
  - Monospace (shortcuts, CLI, timers, badges): `"SF Mono", ui-monospace, SFMono-Regular, Menlo, monospace`
  - Fluid projector-safe scale using `clamp()` so text remains crisp on both `1280×720` conference projectors and `5K` displays.
- **Themes & Logo:** Automatic `prefers-color-scheme: light | dark` plus manual `data-theme="system" | "light" | "dark"` override, with semantic accents mirroring Right Meow's [Theme.swift](../macos/Sources/UI/DesignSystem/Theme.swift) (`accent`, `success`, `warning`, `blocker`). `Topbar.astro` switches between `logo-white-on-black.svg` (light theme) and `logo-black-on-white.svg` (dark theme); `favicon.svg` adapts automatically via `@media (prefers-color-scheme: dark)`.
- **Motion:** Fast, snappy `~180 ms` cubic-bezier slide transitions; completely disabled under `@media (prefers-reduced-motion: reduce)` (instant swap).

### 5.2 Responsive & Print / PDF Support
- **Desktop / Projector (`≥ 900 px`):** Centered `16:9` slide stage (`max-width: 1200 px`) with generous breathing room.
- **Tablet / Mobile (`< 900 px`):** Stacks mockup below copy cleanly with vertical scroll fallback if needed, keeping swipe & tap navigation accessible.
- **Print / PDF (`@media print`):** Hides navigation chrome, timer HUD, and speaker notes; renders every `<section class="slide">` as one clean landscape page (`break-after: page`) for instant PDF handout export.

### 5.3 Accessibility (WCAG AA)
- Landmark structure: `<header>` (minimal deck title + slide counter), `<main aria-roledescription="carousel" aria-label="Right Meow feature slideshow">`, each slide as `<section id="slide-N" aria-roledescription="slide" aria-label="Slide N of 13: ...">`.
- Inactive slides receive `inert` and `aria-hidden="true"` so keyboard focus and screen readers stay strictly inside the active slide.
- Polite `aria-live="polite"` visually hidden region announces `"Slide N of 13: <Title>"` on navigation.
- Minimum `4.5:1` contrast for all body text and `3:1` for UI chrome/badges in both light and dark modes; visible `:focus-visible` outlines on all controls.

---

## 6. Monorepo, CI/CD & Deployment Integration

Per [monorepo.md](./monorepo.md):

### 6.1 Root `Makefile` Targets
```makefile
website-dev:
	npm --prefix website start

website-build:
	npm --prefix website run build

website-format:
	npm --prefix website run format

website-lint:
	./website/scripts/lint.sh
```
Root `lint` delegates to `macos-lint`, `website-lint`, and `gh actions-lock --verify`.

### 6.2 Validation Script (`website/scripts/lint.sh`)
Self-resolving script (`WEBSITE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"`) running on both macOS and `ubuntu-latest`:
1. **Formatting check:** Runs `npm run format:check` (Prettier + `prettier-plugin-astro`).
2. **Astro & TypeScript check:** Runs `npm run check` (`astro check`).
3. **Production static build:** Runs `npm run build` (`astro build`), emitting the static site to `website/dist/`.
4. **Built-output HTML, ARIA, asset & zero-CDN verification (`website/dist/`):**
   - Asserts `1 <= slide_count <= 20` (`data-slide` sections in `website/dist/index.html`) and sequential IDs `slide-1` … `slide-N`.
   - Verifies `<!doctype html>`, `<title>`, `<main>`, every slide has `aria-roledescription="slide"` and a non-empty `aria-label`, and every local `href`/`src`/`og:image` resolves to an existing file under `website/dist/`.
   - Fails if generated HTML, CSS, or JS under `website/dist/` references external runtime scripts, stylesheets, fonts, imports, or CDN trackers (external `<a href="https://github.com/...">` hyperlinks are allowed).

### 6.3 CI Integration (`.github/workflows/ci.yml`) & Dependabot
- The `changes` job emits `website` (`true` on `push`/`merge_group`, or on `pull_request` when any changed file matches `^(website/|\.github/workflows/(ci|website)\.yml$)`).
- The `website-ci` job runs on `ubuntu-latest` (`permissions: { contents: read }`, `if: ${{ needs.changes.outputs.website == 'true' }}`):
  - Checks out the repo (`persist-credentials: false`).
  - Sets up Node via `actions/setup-node` with `node-version-file: website/package.json`, `cache: npm`, and `cache-dependency-path: website/package-lock.json`.
  - Runs `npm --prefix website ci` followed by `./website/scripts/lint.sh`.
- `website-ci` remains in `ci-required.needs`.
- `.github/dependabot.yml` registers an `npm` ecosystem entry for `directory: "/website"` on a weekly schedule.

### 6.4 Deployment (`.github/workflows/website.yml`)
- Triggered on `push` to `main` with `paths: ['website/**', '.github/workflows/website.yml']` and `workflow_dispatch`.
- Top-level `permissions: { contents: read }` and `concurrency: { group: deploy-website, cancel-in-progress: false }`.
- `build` job on `ubuntu-latest` (`permissions: { contents: read }`):
  - Checks out the repo (`persist-credentials: false`).
  - Sets up Node via `actions/setup-node` with `node-version-file: website/package.json`, `cache: npm`, and `cache-dependency-path: website/package-lock.json`.
  - Runs `npm --prefix website ci` and `./website/scripts/lint.sh` (which builds and validates `website/dist/`).
  - Uploads `website/dist` via locked `actions/upload-pages-artifact`.
- `deploy` job on `ubuntu-latest` (`needs: [build]`, `permissions: { pages: write, id-token: write }`):
  - Sets `environment: { name: github-pages, url: ${{ steps.deployment.outputs.page_url }} }`.
  - Publishes via locked `actions/deploy-pages`.
- All workflow `uses:` references are pinned in `.github/workflows/actions.lock`.
- Never creates GitHub Releases or tags so macOS Homebrew Cask `livecheck` remains unaffected.

---

## 7. Verification Standards

1. **Automated (`./website/scripts/lint.sh`):** Prettier formatting (`format:check`), `astro check`, `astro build` into `website/dist/`, slide count `≤ 20` (13 slides), valid HTML/ARIA landmarks, all relative asset paths resolve inside `website/dist/`, and zero external runtime CDNs.
2. **Local dev & static preview:** `npm --prefix website start` (`astro dev`) starts the dev server cleanly, and `npm --prefix website run preview` serves the built `website/dist/` output identically.
3. **Interactive & timing verification:**
   - All 13 slides render cleanly at `1280×720` (projector), `1440×900` (laptop), and `390×844` (mobile) in both light and dark modes, with the adaptive ASCII cat header logo switching cleanly between light and dark themes.
   - Keyboard navigation (`←`/`→`, `Space`, `1`–`0`, `Home`/`End`, `G`, `N`, `T`, `P`, `R`, `Shift+R`, `Shift+A`, `L`, `Esc`), path-based deep-linking (`/`, `/2` … `/13`), and browser Back/Forward (`popstate`) work without console errors.
   - Pacing timer accurately counts down `0:23` per slide (`5:00` total) and advances on `0:00` in Auto-Advance mode, stopping at Slide 13.
   - `prefers-reduced-motion: reduce` disables slide transitions; `@media print` paginates cleanly to 13 landscape pages.
4. **CI isolation:** A `website/`-only PR skips `swift-lint` and `build-and-test`, runs `website-ci` + `lint`, and passes `ci-required`.

---

## 8. Change Log

- **v6 (2026-12-10):** Migrate the website specification to **Astro** (`output: 'static'` building into `website/dist/`): modular `.astro` layouts and per-slide components, strict TypeScript client scripts (`deck.ts`, `timer.ts`), Node `26` LTS via `website/package.json` `engines.node` + `actions/setup-node` `node-version-file`, pinned Prettier + `prettier-plugin-astro`, `npm start` (`astro dev`), built `dist/` validation and GitHub Pages artifact upload, and reconciliation of all 13-slide / 23 s pacing and adaptive ASCII cat logo references.
- **v5 (2026-12-09):** Split remaining multi-concept slides (Title vs. Problem, Copilot Delegate vs. Follow-Through, Partial Outages vs. Activity Log) into a clean 15-slide × 20 s (5:00) deck where every slide owns one single idea; apply full simplicity pass (varied layouts, zero bullet walls, honest macOS chrome).
- **v4 (2026-12-09):** Fix progression logic into a cohesive 12-slide × 25 s (5:00) deck: untangle Slide 1 hook/problem funnel from Slide 2's Focus Stage reveal, split Snooze/Skip from Workspaces, split Swift 6 concurrency from Keychain privacy, remove mismatched eyebrow numbers, and apply accuracy fixes.
- **v3 (2026-12-09):** Remove all npm/Node package dependencies (registry blocked in local environment); implement zero-dependency static HTML/CSS/vanilla ES-module JS directly in `website/` with pure-Python/bash validation and staged GitHub Pages deployment.
- **v2 (2026-12-09):** Allow project-local Node dependencies and an optional lightweight SSG, require Prettier formatting, and define reproducible npm installs, generated-output validation, and deployment from `website/dist/`.
- **v1 (2026-12-09):** Initial living specification defining the zero-dependency static HTML/CSS/JS slideshow website in `website/` (10-slide × 30 s lightning-talk deck, pacing timer & Ignite auto-advance, accessibility/print contracts, validation script, and GitHub Pages CI/CD integration).
