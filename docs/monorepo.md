# Monorepo Architecture — Living Specification

> **Status:** Living Spec · v1
> **Scope:** Repository topology, project isolation (`macos/` and `website/`), root-level invariants, task runner contract, Dependabot, path-aware CI, and release/deployment boundaries
> **Related:** [architecture.md](./architecture.md) · [ci-cd.md](./ci-cd.md) · [testing.md](./testing.md)

---

## 1. Purpose & Principles

Right Meow is organized as a **lightweight multi-project monorepo** housing independent deliverables—the native macOS app (`macos/`) and the static marketing/documentation website (`website/`)—under one repository without coupling their toolchains, dependencies, or CI runtimes.

### Non-Negotiable Monorepo Principles
1. **Strict project isolation:** Each top-level project (`macos/`, `website/`) owns its manifest, lockfile, formatter/linter config, tests, scripts, and build outputs. No Swift files live outside `macos/`; no web toolchain files (`package.json`, `node_modules/`, etc.) live at the repository root.
2. **Self-resolving project scripts:** Every script inside `<project>/scripts/` resolves its own project root from `BASH_SOURCE[0]` so it behaves identically whether invoked from the repository root (`./macos/scripts/run-tests.sh`) or from inside the project directory (`./scripts/run-tests.sh`).
3. **Path-aware CI with a single required check:** Pull requests only run the expensive CI jobs for projects they actually touch, while always reporting through the single `ci-required` branch-protection gate.
4. **Root `Casks/` invariant for Homebrew:** `Casks/right-meow.rb` lives at the repository root because Homebrew taps only discover casks under `<repo-root>/Casks/`.
5. **Independent release and deployment lifecycles:** GitHub Releases (`v*.*.*` tags) belong exclusively to the macOS app so Homebrew Cask `livecheck` (`strategy :github_latest`) stays accurate; the static website deploys continuously from `main` without creating GitHub Releases.

---

## 2. Repository Topology

```text
right-meow/
├── .github/
│   ├── dependabot.yml                 # Per-project dependency ecosystems (/macos, /, /website)
│   ├── skills/                        # Repository-wide agent skills
│   └── workflows/
│       ├── actions.lock               # Single locked Actions manifest across all workflows
│       ├── ci.yml                     # Path-aware monorepo CI terminating in `ci-required`
│       ├── release.yml                # macOS app release & Homebrew Cask PR (`v*.*.*` tags)
│       └── website.yml                # Static website deployment from `main` (when website/ exists)
├── .vscode/
│   └── launch.json                    # Debug/Release launch configs targeting macos/
├── Casks/
│   └── right-meow.rb                  # Homebrew Cask (must remain at repository root)
├── docs/                              # Repository-wide living specifications
├── macos/                             # Native macOS SwiftPM application
│   ├── .swift-format                  # Swift formatting & lint rules
│   ├── Package.swift                  # Swift 6.2 manifest & module DAG
│   ├── Package.resolved               # Pinned SwiftPM dependencies
│   ├── Features/                      # Gherkin .feature specifications
│   ├── Sources/                       # Swift modules (Domain, GitHubAPI, Storage, AI, AppCore, UI, AppComposition, RightMeowApp)
│   ├── Tests/                         # Swift Testing & Cucumber test targets
│   └── scripts/                       # macOS build, test, lint, UI smoke, and release scripts
├── website/                           # Static website (future project subtree)
├── .gitignore                         # Shared ignore rules (unanchored build/cache dirs)
├── LICENSE
├── Makefile                           # Unified root task runner delegating to project subtrees
└── README.md
```

### Root Ownership Matrix
| Root Path | Owner / Purpose | Invariant |
| :--- | :--- | :--- |
| `macos/` | macOS SwiftPM application | Self-contained Swift package; openable directly via `open macos/Package.swift`. |
| `website/` | Static website | Self-contained web project; zero coupling to Swift or Xcode toolchains. |
| `Casks/right-meow.rb` | Homebrew distribution | Must stay at repository root for `brew tap abraham/right-meow`. |
| `.github/` | CI/CD, Dependabot, skills | Required at repository root by GitHub. |
| `docs/` | Living specifications | Repository-wide architectural and operational specs. |
| `Makefile` | Root developer entry point | Delegates cleanly to `macos/` and `website/` targets. |
| `.gitignore`, `.vscode/`, `README.md`, `LICENSE` | Shared repository metadata | Applies across the entire repository. |

---

## 3. Project Contracts

### 3.1 `macos/` (SwiftPM App)
- **Package root:** `macos/Package.swift` uses default SwiftPM directory layout (`Sources/`, `Tests/`).
- **Formatting & linting:** `macos/.swift-format` defines Swift style rules; `macos/scripts/swift-lint.sh` runs `swift format` from `macos/`.
- **Feature test discovery:** `macos/Tests/FeatureTests/FeatureTestRunner.swift` resolves `packageRootURL` (3 levels up → `macos/`), discovering `macos/Features/*.feature` and writing `macos/build/cucumber-report.json`.
- **Scripts (`macos/scripts/`):** Every script computes `MACOS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"` and `cd "$MACOS_ROOT"` before executing:
  - `run-tests.sh` — runs `swift test` (adding the Testing macro plugin path under Command Line Tools).
  - `run-ui-smoke.sh` — builds with `--traits UITesting`, assembles `macos/build/RightMeow.app`, and writes `macos/build/ui-smoke-report.json`.
  - `build-release-app.sh` — builds release arm64 binary (rejecting `--uitesting` strings), ad-hoc signs, and writes `macos/build/RightMeow-<version>-macos.zip` + `.sha256`.
  - `render-cask.sh` — renders the Homebrew Cask formula to stdout.
  - `swift-lint.sh` — runs `swift format lint --strict` (or `--fix`).
  - `check-fixtures-redacted.sh` — scans `macos/Tests/` and `macos/Features/` for secrets and validates Gherkin syntax.
- **Ephemeral build artifacts:** `macos/.build/` and `macos/build/` are untracked and ignored via `.gitignore`.
- **Editor integration:** `.vscode/launch.json` sets `cwd` to `${workspaceFolder}/macos`; Xcode opens `macos/Package.swift`.

### 3.2 `website/` (Static Website)
- **Self-contained subtree:** Owns its own manifest, lockfile, source directory, linter/formatter config, build output directory (e.g., `website/dist/`), and `website/.gitignore` for web-specific artifacts (`node_modules/`, `dist/`, framework caches).
- **Zero macOS dependency:** Builds and validates entirely on `ubuntu-latest` in CI and locally without Xcode or Swift installed.
- **Homepage linkage:** Once publicly hosted, `macos/scripts/render-cask.sh` points the Cask `homepage` field to the website URL.

### 3.3 Root `Makefile`
The root `Makefile` exposes namespaced per-project targets alongside convenient top-level defaults and repo-wide gates:

```makefile
# Namespaced macOS targets
macos-build          # swift build --package-path macos
macos-test           # ./macos/scripts/run-tests.sh
macos-features       # ./macos/scripts/run-tests.sh --filter FeatureTests
macos-ui-smoke       # ./macos/scripts/run-ui-smoke.sh
macos-format         # ./macos/scripts/swift-lint.sh --fix
macos-format-check   # ./macos/scripts/swift-lint.sh
macos-check-fixtures # ./macos/scripts/check-fixtures-redacted.sh
macos-lint           # macos-format-check + macos-check-fixtures
macos-run            # swift run --package-path macos RightMeow
macos-clean          # swift package --package-path macos clean

# Namespaced website targets (added with website/)
website-dev          # Start local static-site dev server
website-build        # Build production static bundle into website/dist/
website-lint         # Lint/validate HTML, links, and formatting

# Convenience aliases & repo-wide gates
build / test / features / ui-smoke / format / format-check / run / clean  -> macos-*
lint                 # Project linters + `gh actions-lock --verify`
ci-local             # Full local verification across repo gates
```

---

## 4. CI/CD, Dependabot & Release Architecture

### 4.1 Dependabot (`.github/dependabot.yml`)
Each project registers its own ecosystem directory while GitHub Actions remains rooted at `/`:

```yaml
version: 2
updates:
  - package-ecosystem: "swift"
    directory: "/macos"
    schedule:
      interval: "weekly"
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
  # Added when website/ introduces a package manager:
  # - package-ecosystem: "npm"
  #   directory: "/website"
  #   schedule:
  #     interval: "weekly"
```

### 4.2 Path-Aware Continuous Integration (`.github/workflows/ci.yml`)
`ci.yml` never places `paths:` filters on `on.pull_request:` (which would leave the required `ci-required` check permanently pending when skipped). Instead, a lightweight `changes` job classifies modified paths using native `git diff --name-only` (zero extra third-party Actions to lock):

```text
  pull_request / merge_group / push(main)
        │
        ▼
     changes (ubuntu-latest, ~5 s)
        │  outputs: macos (true|false), website (true|false)
        │
        ├──► lint (ubuntu-latest)             [always: gh actions-lock --verify; if macos: check-fixtures-redacted.sh]
        ├──► swift-lint (macos-26)            [if: needs.changes.outputs.macos == 'true']
        ├──► build-and-test (macos-26)        [if: needs.changes.outputs.macos == 'true']
        └──► website-ci (ubuntu-latest)       [if: needs.changes.outputs.website == 'true']
                    │
                    ▼
             ci-required (ubuntu-latest, permissions: {})
             if: always() && !cancelled()
             Fails iff any needed job result is `failure` or `cancelled`
```

#### Path Classification Rules
- **`push` (`main`) and `merge_group`:** All project outputs (`macos`, `website`) evaluate to `true` so default-branch and merge-queue runs always perform complete verification.
- **`pull_request`:**
  - `macos=true` when any changed file matches `^macos/` or `^\.github/workflows/(ci|release)\.yml$`.
  - `website=true` when any changed file matches `^website/` or `^\.github/workflows/(ci|website)\.yml$`.
- **Caching & artifacts (`build-and-test`):**
  - SwiftPM cache paths: `macos/.build` and `~/Library/Caches/org.swift.swiftpm`, keyed on `hashFiles('macos/Package.swift', 'macos/**/Package.resolved')`.
  - Uploaded test reports: `macos/build/cucumber-report.json` and `macos/build/ui-smoke-report.json`.

### 4.3 macOS Releases (`.github/workflows/release.yml`)
- Triggered on `v*.*.*` tags (and `workflow_dispatch`), scoped strictly to the macOS app.
- Runs `./macos/scripts/check-fixtures-redacted.sh`, `./macos/scripts/run-tests.sh`, `./macos/scripts/run-ui-smoke.sh`, `./macos/scripts/build-release-app.sh`, and `./macos/scripts/render-cask.sh`.
- Publishes `RightMeow-<version>-macos.zip`, its `.sha256`, and `right-meow.rb` to GitHub Releases.
- Opens or updates a PR modifying root `Casks/right-meow.rb` on `main`.
- Concurrency group `deploy-release` (`cancel-in-progress: false`) ensures serialized releases.

### 4.4 Static Website Deployment (`.github/workflows/website.yml`)
- Triggered on `push` to `main` with `paths: ['website/**', '.github/workflows/website.yml']` and `workflow_dispatch`.
- Builds static assets on `ubuntu-latest` and deploys via least-privilege, job-scoped permissions (e.g., `pages: write`, `id-token: write` for GitHub Pages) with concurrency group `deploy-website` (`cancel-in-progress: false`).
- **Never creates GitHub Releases or `v*.*.*` tags**, keeping GitHub Releases dedicated to the macOS app and Homebrew Cask `livecheck`.

---

## 5. Verification Standards

The monorepo must continuously satisfy these invariants:
1. **Root and project-local parity:** `make ci-local` from repo root and `./scripts/run-tests.sh` / `./scripts/swift-lint.sh` from `macos/` both pass identically.
2. **Release hygiene:** `./macos/scripts/build-release-app.sh` produces a clean, ad-hoc-signed archive free of `--uitesting` symbols, and `./macos/scripts/render-cask.sh` produces Ruby-valid Cask output targeting root `Casks/right-meow.rb`.
3. **CI gating:** `ci-required` passes on macOS-only PRs, website-only PRs, docs-only PRs (with unaffected project jobs cleanly skipped), and full `main` / `merge_group` runs.
4. **Lockfile & permissions hygiene:** `gh actions-lock --verify` passes across all workflows under `.github/workflows/`, and every workflow declares explicit least-privilege `permissions:`.

---

## 6. Change Log

- **v1 (2026-12-09):** Initial living specification defining the Right Meow monorepo architecture (`macos/`, future `website/`, root `Casks/` invariant, self-resolving scripts, root `Makefile`, Dependabot, path-aware `ci.yml` → `ci-required`, and separated macOS release vs. website deployment workflows).
