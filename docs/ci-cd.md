# CI/CD, GitHub Actions & Homebrew Cask — Living Specification

> **Status:** Living Spec · v1 (Baseline)
> **Scope:** GitHub Actions CI workflows, action dependency locking, least-privilege security, branch ruleset gate, macOS release packaging, and Homebrew Cask distribution
> **Related:** [architecture.md](./architecture.md) · [testing.md](./testing.md) · [ui.md](./ui.md)

---

## 1. Purpose & CI/CD Principles

Right Meow's CI/CD pipeline provides fast, deterministic pull-request validation and repeatable macOS releases distributed via a **Homebrew Cask** (initially un-notarized / ad-hoc signed, with a clean upgrade path to Developer ID signing and Apple notarization).

### Non-Negotiable CI/CD Standards
1. **Least-privilege `GITHUB_TOKEN` permissions:** Every workflow in `.github/workflows/` explicitly declares a top-level `permissions:` block (`contents: read` or `{}`). Write permissions (`contents: write`, etc.) are declared **only** on the specific release job that requires them—never on lint or test jobs.
2. **Pinned Actions via `gh-actions-lock`:** All `uses:` references across `.github/workflows/` are locked in `.github/workflows/actions.lock` using `gh actions-lock`, and the CI `lint` job fails whenever `gh actions-lock --verify` detects drift.
3. **Single required status check (`ci-required`):** `ci.yml` terminates in a single `ci-required` gate job depending on all PR-blocking jobs. The GitHub repository ruleset requires **only `ci-required`**, allowing jobs to be added, split, or renamed purely in code.
4. **One deploy/release at a time (`concurrency`):** Every release/publish job uses a target-scoped `concurrency` group with `cancel-in-progress: false` so concurrent releases can never overwrite or interleave artifacts.
5. **Credential hygiene:** Every `actions/checkout` step sets `persist-credentials: false`, and workflows never expose secrets to untrusted pull request code.

---

## 2. Workflow Inventory

| Workflow File | Triggers | Purpose | Blocking Gate |
| :--- | :--- | :--- | :--- |
| `.github/workflows/ci.yml` | `pull_request`, `merge_group`, `push` (`main`) | Lint, lockfile verification, Swift checks, unit + Cucumber tests, macOS build + UI smoke | `ci-required` |
| `.github/workflows/release.yml` | `push` tags (`v*.*.*`), `workflow_dispatch` | Test, build ad-hoc `.app` archive + SHA-256, publish GitHub Release, validate/output Homebrew Cask update | — *(tag release)* |

All action dependencies across both workflows are locked together in `.github/workflows/actions.lock`.

---

## 3. Continuous Integration (`.github/workflows/ci.yml`)

### 3.1 Job Graph

```text
  pull_request / merge_group / push(main)
        │
        ├──► lint (ubuntu-latest)                 [actions.lock, actionlint, fixture secret scan, Gherkin check]
        ├──► swift-lint (macos-26)                [swift-format lint --strict (.swift-format)]
        ├──► unit-and-feature-tests (macos-26)    [Swift Testing suites + Cucumber Features/*.feature]
        └──► build-and-ui-smoke (macos-26)        [Build RightMeow.app + XCUITest --uitesting smoke]
                    │
                    ▼
             ci-required (ubuntu-latest, permissions: {})   ◄── Single branch ruleset required check
```

### 3.2 Canonical Workflow Specification

```yaml
name: CI

on:
  pull_request:
  merge_group:
  push:
    branches: [main]

permissions:
  contents: read

concurrency:
  group: ci-${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

jobs:
  lint:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    env:
      GH_TOKEN: ${{ github.token }}
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - name: Verify GitHub Actions lockfile
        run: |
          gh extension install github/gh-actions-lock --pin <latest-release-tag>
          gh actions-lock --verify
      - name: Lint workflow syntax
        run: actionlint
      - name: Verify fixtures are redacted & Gherkin syntax is valid
        run: ./scripts/check-fixtures-redacted.sh

  swift-lint:
    runs-on: macos-26
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - name: Check Swift formatting & lint rules
        run: ./scripts/swift-lint.sh

  unit-and-feature-tests:
    runs-on: macos-26
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - name: Restore SwiftPM cache
        uses: actions/cache@v4
        with:
          path: |
            .build
            ~/Library/Caches/org.swift.swiftpm
          key: spm-${{ runner.os }}-${{ runner.arch }}-${{ hashFiles('**/Package.resolved') }}
          restore-keys: |
            spm-${{ runner.os }}-${{ runner.arch }}-
      - name: Run module tests & Cucumber feature specs
        run: ./scripts/run-tests.sh --strict-concurrency --with-cucumber-report
      - name: Upload Cucumber & XCResult artifacts
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: test-reports
          path: |
            build/cucumber-report.json
            build/TestResults.xcresult

  build-and-ui-smoke:
    runs-on: macos-26
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - name: Build RightMeow.app & run XCUITest smoke suite
        run: ./scripts/run-ui-smoke.sh
      - name: Upload UI smoke diagnostics on failure
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: ui-smoke-failure
          path: build/UISmoke.xcresult

  ci-required:
    if: ${{ !cancelled() }}
    needs: [lint, swift-lint, unit-and-feature-tests, build-and-ui-smoke]
    runs-on: ubuntu-latest
    permissions: {}
    steps:
      - if: ${{ contains(needs.*.result, 'failure') || contains(needs.*.result, 'cancelled') }}
        run: exit 1
```

### 3.3 Lockfile & Ruleset Maintenance Rules
- **Updating `actions.lock`:** Run `gh actions-lock` from the repo root whenever any workflow is added or any `uses:` line changes, and commit `.github/workflows/actions.lock` in the **same commit**. Never use `--accept-moved` in automation.
- **Pinning `gh-actions-lock`:** Check the latest release tag via `gh release view --repo github/gh-actions-lock --json tagName -q .tagName` when setting up `ci.yml`.
- **Adding or renaming CI jobs:** Always update `ci-required.needs` in the same PR so new jobs automatically block merges without touching repository settings.
- **Branch ruleset setup (one-time manual step after merging `ci.yml`):**
  1. Merge `ci.yml` to `main` so the `ci-required` check registers.
  2. Configure the `main` branch ruleset to require **only** `ci-required` (source: GitHub Actions).
- **Local workflow checks:** Run `actionlint`, `zizmor` (if installed), and `gh actions-lock --verify` before pushing workflow changes.
- **Swift formatting:** `swift-lint` runs `./macos/scripts/swift-lint.sh`, which calls the toolchain's bundled `swift format lint --strict` on `Sources`, `Tests`, and `Package.swift` under `macos/` using `macos/.swift-format` (4-space indent, 120 columns). It runs on `macos-26` so CI uses the same swift-format as local Xcode builds. Fix violations locally with `make format` (`./macos/scripts/swift-lint.sh --fix`).
- **Path-aware monorepo gating:** `ci.yml` runs a lightweight `changes` job first (`git diff --name-only`) so macOS jobs (`swift-lint`, `build-and-test`) skip cleanly on non-macOS PRs while `ci-required` still reports on every PR (see [monorepo.md](./monorepo.md)).

---

## 4. Release Packaging (`.github/workflows/release.yml`)

Releases are triggered by semantic version tags (`v0.1.0`, `v0.2.0`, etc.). Build/verification jobs run without write access; only the final `publish-release` job receives `contents: write` and a deploy concurrency guard.

### 4.1 Release Pipeline Specification

```yaml
name: Release

on:
  push:
    tags:
      - "v*.*.*"
  workflow_dispatch:
    inputs:
      tag:
        description: "Existing version tag to package (e.g. v0.1.0)"
        required: true
        type: string

permissions:
  contents: read

jobs:
  build-archive:
    runs-on: macos-26
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v7
        with:
          ref: ${{ inputs.tag || github.ref }}
          persist-credentials: false
      - name: Run full module & Cucumber tests
        run: ./scripts/run-tests.sh --strict-concurrency
      - name: Build universal/arm64 Release .app bundle (ad-hoc signed in v1)
        run: ./scripts/build-release-app.sh --version "${VERSION}"
      - name: Package .zip archive & SHA-256 checksum
        run: |
          ditto -c -k --sequesterRsrc --keepParent build/RightMeow.app "build/RightMeow-${VERSION}-macos.zip"
          shasum -a 256 "build/RightMeow-${VERSION}-macos.zip" > "build/RightMeow-${VERSION}-macos.zip.sha256"
      - name: Upload release artifacts
        uses: actions/upload-artifact@v4
        with:
          name: release-artifacts
          path: |
            build/RightMeow-*-macos.zip
            build/RightMeow-*-macos.zip.sha256

  publish-release:
    needs: [build-archive]
    runs-on: ubuntu-latest
    permissions:
      contents: write
    concurrency:
      group: deploy-release
      cancel-in-progress: false
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - name: Download release artifacts
        uses: actions/download-artifact@v4
        with:
          name: release-artifacts
          path: dist
      - name: Generate Homebrew Cask stanza & release notes
        run: ./scripts/render-cask.sh dist/ > dist/right-meow.rb
      - name: Publish GitHub Release
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          gh release create "${TAG}" \
            dist/RightMeow-*.zip \
            dist/RightMeow-*.zip.sha256 \
            dist/right-meow.rb \
            --generate-notes \
            --notes-file dist/RELEASE_NOTES.md
```

### 4.2 Packaging Details (v1 — Un-Notarized / Ad-Hoc Signed)
- **Archive tool:** Always use macOS `ditto -c -k --sequesterRsrc --keepParent` (not plain `zip`) so macOS bundle symlinks, resource forks, and executable permissions remain intact.
- **Signing in v1:** Apply local ad-hoc signing (`codesign --force --deep --sign - build/RightMeow.app`) so macOS Apple Silicon allows execution cleanly after quarantine handling.
- **Bundle version injection:** Derive `CFBundleShortVersionString` from the git tag (strip leading `v`) and `CFBundleVersion` from commit count / build number so macOS Launch Services and `brew upgrade --cask` detect upgrades cleanly.
- **Architecture target:** Build `arm64` (Apple Silicon) or universal (`arm64` + `x86_64`) depending on deployment target; name the archive clearly (`RightMeow-<version>-macos.zip`) with a matching `.sha256` file.

---

## 5. Homebrew Cask Distribution

Initial un-notarized releases are distributed by hosting `Casks/right-meow.rb` directly in `abraham/right-meow` as a self-hosted Homebrew tap (`brew tap abraham/right-meow https://github.com/abraham/right-meow`). Because Homebrew 5+/7+ removed `--no-quarantine` and enforces Gatekeeper notarization on the official `homebrew/cask` tap, a custom tap is required until Apple Developer ID signing and notarization are enabled.

### 5.1 Cask Formula Template (`Casks/right-meow.rb`)

```ruby
cask "right-meow" do
  version "0.1.0"
  sha256 "<sha256-from-release-artifact>"

  url "https://github.com/abraham/right-meow/releases/download/v#{version}/RightMeow-#{version}-macos.zip",
      verified: "github.com/abraham/right-meow/"
  name "Right Meow"
  desc "Focus on the next GitHub task"
  homepage "https://github.com/abraham/right-meow"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "RightMeow.app"

  zap trash: [
    "~/Library/Application Support/RightMeow",
    "~/Library/Caches/RightMeow",
    "~/Library/Preferences/com.abraham.right-meow.plist",
  ]

  caveats <<~EOS
    Right Meow is not yet notarized with Apple.
    On macOS 26/27, approve the first launch in System Settings:
      1. Open Right Meow once and click "Done" on the Gatekeeper alert.
      2. Open System Settings › Privacy & Security › Security and click "Open Anyway".
    Or clear the quarantine attribute manually after installing or upgrading:
      xattr -dr com.apple.quarantine /Applications/RightMeow.app
  EOS
end
```

### 5.2 Homebrew Cask Quality & Verification
- **Audit in CI / tap PR:** Validate the rendered cask on macOS with:
  - `brew style Casks/right-meow.rb`
  - `brew audit --cask Casks/right-meow.rb` *(note: strict Gatekeeper signing audit applies to official `homebrew/cask` and passes automatically once Developer ID notarization is added)*
- **Clean uninstall (`zap`):** Ensure `zap trash:` removes `~/Library/Application Support/RightMeow`, `~/Library/Caches/RightMeow`, and preferences (matching [storage.md](./storage.md)), while leaving `brew uninstall --cask right-meow` non-destructive of user state until `--zap` is explicitly passed.
- **Tap update flow:**
  - `release.yml` renders `right-meow.rb`, attaches it to the GitHub Release, and opens/updates a PR (`chore/cask-<tag>`) updating `Casks/right-meow.rb` on `main`.
- **End-user install & upgrade commands (Homebrew 5+/7+):**
  - Tap & install:
    ```bash
    brew tap abraham/right-meow https://github.com/abraham/right-meow
    brew install --cask abraham/right-meow/right-meow
    ```
    *(then authorize via **System Settings › Privacy & Security › Open Anyway** or `xattr -dr com.apple.quarantine /Applications/RightMeow.app`)*
  - Upgrade: `brew upgrade --cask abraham/right-meow/right-meow` *(re-approve or clear quarantine on un-notarized upgrades)*
  - Full removal: `brew uninstall --cask --zap abraham/right-meow/right-meow`

---

## 6. Fast-Follow Upgrade Path: Developer ID Signing & Notarization

When ready to adopt an Apple Developer ID certificate, `release.yml` upgrades cleanly without changing the Homebrew Cask URL structure:
1. Import Developer ID Application `.p12` into a temporary ephemeral Keychain inside `build-archive` (deleted in an `if: always()` cleanup step).
2. Sign with Hardened Runtime (`codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" RightMeow.app`).
3. Submit archive to Apple notarization via `xcrun notarytool submit --wait`, staple ticket (`xcrun stapler staple RightMeow.app`), and re-archive with `ditto`.
4. Remove the `caveats` block (Gatekeeper / `xattr` instructions) from `Casks/right-meow.rb`—and optionally submit to official `homebrew/cask`.

---

## 7. Performance Targets & Open Questions

### CI Budgets
- **`lint` job:** `< 30 s` on `ubuntu-latest`.
- **`unit-and-feature-tests` job:** `< 3 min` warm cache (`< 5 min` cold).
- **End-to-end PR `ci-required` wall clock:** `<= 6 min`.

### Open Questions to Finalize During Implementation
- **Tap hosting:** Initial releases use `abraham/right-meow` directly as a self-hosted Homebrew tap (`Casks/right-meow.rb` updated via automated PR from `release.yml`); once Developer ID notarization is enabled, consider migrating to official `homebrew/cask` or a dedicated `abraham/homebrew-tap` repo.
- **Minimum macOS floor (`:tahoe` 26 vs. `:golden_gate` 27):** Defaulting to `>= :tahoe` (macOS 26+) supports both macOS 26 Tahoe and current macOS 27 while keeping `macos-26` GitHub-hosted runners and Apple Silicon APIs aligned; revisit if macOS 27-only APIs are adopted.
- **macOS runner pinning:** Pin `macos-26` (moving to `macos-27` once GA on GitHub-hosted runners) and explicitly select Xcode version via `xcode-select` so Swift toolchain upgrades are intentional PRs rather than surprise runner flips.

### Change Log
- **v1.1 (2026-12-06):** Updated for Homebrew 5+/7+ (removed deprecated `--no-quarantine` flag, documented macOS 26/27 **System Settings › Privacy & Security › Open Anyway** & `xattr` caveats, personal tap requirement for un-notarized casks) and updated CI/Cask macOS baselines (`macos-26` runners, `depends_on macos: ">= :tahoe"`, `arch: :arm64`).
- **v1 (2026-12-06):** Split out from `testing-and-ci.md` into a dedicated CI/CD living specification covering hardened GitHub Actions workflows (`permissions`, `gh-actions-lock`, `ci-required` gate, job-level `deploy-release` concurrency), un-notarized macOS `.app` archive packaging, Homebrew Cask formula & quarantine UX, and the fast-follow Developer ID notarization path.
