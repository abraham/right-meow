# Right Meow

```text
                    /\                                 /\
                   /  \                               /  \
                  / /\ \                             / /\ \
                 / /  \ \                           / /  \ \
                / /    \ \     .-------------.     / /    \ \
               / /      \ \.--'   |   |   |   '--./ /      \ \
              / /        \'       |   |   |       '/        \ \
             / /                                             \ \
            | |                                               | |
            | |        .-------.             .-------.        | |
            | |       /  .###.  \           /  .###.  \       | |
            | |      |  #o#####  |         |  #o#####  |      | |
            | |      |  #######  |         |  #######  |      | |
            | |      |   #####   |         |   #####   |      | |
            | |       \   ###   /           \   ###   /       | |
     ---.__ | |        '-------'   .-----.   '-------'        | | __.---
   ---------| |                    \     /                    | |---------
     ---.''  \ \                    '. .'                    / /  ''.---
              \ \                     |                     / /
        .-------------.        \     / \     /        .-------------.
       /               \        '---'   '---'        /               \
 _____|                 |___________________________|                 |_____
|     |   |    |    |   |                           |   |    |    |   |     |
|     |   |    |    |   |                           |   |    |    |   |     |
|      \_/ \__/ \__/ \_/                             \_/ \__/ \__/ \_/      |
|                                                                           |
|___________________________________________________________________________|
```

A native macOS app (Swift 6 + SwiftUI) for focusing on the next GitHub task.

Right Meow fetches your issues, pull requests, review requests, mentions, notifications, and Copilot cloud agent sessions from GitHub, deduplicates and ranks them with explainable rules, and presents the single best task to act on next.

## Features

- **Single-task focus:** Surfaces the highest-priority GitHub task with clear, explainable ranking reasons.
- **Workspace switching:** Filter between `Personal` (repositories you own) and individual GitHub organizations.
- **In-app actions:** Comment, review pull requests, close or reopen issues and PRs, mark notifications done, snooze or skip items locally, and delegate work to the Copilot cloud agent.
- **Activity Log sidebar:** Inspect a bounded, secret-redacted log of API requests and actions.

## Requirements

- macOS 26+ (Apple Silicon)
- Swift 6.2+ (for building from source)

## Installation

### Homebrew (recommended)

```bash
brew tap abraham/right-meow https://github.com/abraham/right-meow
brew install --cask abraham/right-meow/right-meow
```

To upgrade or uninstall later:

```bash
brew upgrade --cask abraham/right-meow/right-meow
brew uninstall --cask right-meow          # add --zap to also remove app data
```

### Direct download

Download the latest `RightMeow-<version>-macos.zip` from [GitHub Releases](https://github.com/abraham/right-meow/releases/latest), unzip it, and move `RightMeow.app` to `/Applications`.

### First launch (Gatekeeper)

Right Meow is currently ad-hoc signed and not yet notarized with Apple. On macOS 26+:

1. Open Right Meow once and click **Done** on the Gatekeeper alert.
2. Open **System Settings › Privacy & Security › Security** and click **Open Anyway**.

Alternatively, clear the quarantine attribute after installing or upgrading:

```bash
xattr -dr com.apple.quarantine /Applications/RightMeow.app
```

For building from source, see [Development](#development) below.

## Repository Layout

Right Meow is structured as a monorepo (see [Monorepo Architecture](./docs/monorepo.md)):

- `macos/` — Native macOS SwiftPM app (`Package.swift`, `Sources/`, `Tests/`, `Features/`, `scripts/`). Open `macos/Package.swift` directly in Xcode.
- `website/` — Astro + TypeScript static lightning-talk slideshow website (`src/`, `public/`, `astro.config.mjs`, `package.json`).
- `Casks/` — Homebrew Cask formula (kept at repository root for `brew tap`).
- `docs/` — Living engineering and product specifications.

## Development

Sign-in uses GitHub's OAuth Device Flow. Set `RIGHT_MEOW_GITHUB_CLIENT_ID` to a GitHub OAuth App or GitHub App Client ID with Device Flow enabled before launching:

```bash
export RIGHT_MEOW_GITHUB_CLIENT_ID="<your-client-id>"
make run
```

Common commands (from the repository root):

```bash
make build      # Build all macOS SwiftPM targets
make test       # Run unit and Cucumber feature tests
make ui-smoke   # Run the macOS UI smoke suite
make format       # Format Swift sources with swift-format
make website-dev   # Start the Astro website dev server (npm --prefix website start)
make website-build # Build the static Astro website into website/dist/
make website-lint  # Check Prettier formatting, Astro/TS types, build, and dist/ output
make lint         # Run formatting, website lint, actions lockfile, and fixture checks
```

## Releasing

Releases are automated by [`.github/workflows/release.yml`](./.github/workflows/release.yml) when a semantic version tag (`v*.*.*`) is pushed from `main`. No code version bump is required—the pushed tag sets `Info.plist` (`CFBundleShortVersionString`), the runtime `User-Agent` version, the archive name, and the Homebrew Cask.

1. **Tag and push from `main`:**
   ```bash
   git checkout main && git pull --ff-only origin main
   git tag -a v0.1.0 -m "Release v0.1.0"
   git push origin v0.1.0
   ```
2. **Merge the Cask PR:** The workflow runs the test and UI smoke suites, packages and ad-hoc signs `RightMeow.app` (`arm64`), publishes the GitHub Release (`.zip` + `.sha256`), and opens a `chore/cask-<tag>` PR updating `Casks/right-meow.rb`. Merge that PR to update the Homebrew Cask checksum on `main`.

See [CI/CD & Releases](./docs/ci-cd.md) for full details.

## Documentation

Subsystem specifications live in [docs/](./docs/):

- [Architecture](./docs/architecture.md)
- [Core Coordinators](./docs/core.md)
- [Prioritization Engine](./docs/prioritization-engine.md)
- [GitHub API](./docs/github-api.md)
- [GitHub App vs. OAuth App Auth](./docs/github-auth.md)
- [Storage](./docs/storage.md)
- [AI Runtime](./docs/ai.md)
- [UI](./docs/ui.md)
- [Design](./docs/design.md)
- [Testing](./docs/testing.md)
- [CI/CD & Releases](./docs/ci-cd.md)
- [Monorepo Architecture](./docs/monorepo.md)
- [Static Website & Slideshow](./docs/website.md)

## License

MIT — see [LICENSE](./LICENSE).
