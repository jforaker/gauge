# Gauge

**SS–04 · AI usage · by Small Currents**

A quiet read on what remains. Native macOS menu bar readings for Codex, Claude, and Antigravity subscription usage.

## Preview

| Paper | Night |
| --- | --- |
| ![Gauge in Paper appearance](docs/screenshots/gauge-paper-good.png) | ![Gauge in Night appearance](docs/screenshots/gauge-night-good.png) |

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/architecture-night.svg">
  <img alt="Architecture of Gauge. The menu bar status item opens a popover of session and weekly readings. An in-memory store refreshes from the Codex, Claude, and Antigravity CLIs." src="docs/architecture-paper.svg">
</picture>

The status item, the popover, and the CLIs it reads.

## Run

Requires macOS 14 or later and Swift 5.9 or later (Xcode Command Line Tools).

```sh
swift run Gauge
```

Build a standalone app:

```sh
bash scripts/build-app.sh
open dist/Gauge.app
```

## Connect providers

Install the Codex, Claude, and Antigravity CLIs, then sign in to each one:

```sh
codex login
claude auth login
agy
```

Gauge runs those CLIs as your macOS user and reuses their existing sessions. It never collects, copies, or stores your credentials. When launched from Finder, it reads your login-shell `PATH` and also checks common install locations.

Gauge respects `CODEX_HOME` and `CLAUDE_CONFIG_DIR` when they are in its launch environment. Finder does not inherit custom account variables defined only in your shell startup files.

For each read, Gauge requests Codex rate limits through its app-server interface, Claude usage through its control interface, and Antigravity Gemini model quotas through `agy usage --json`. It sends no user prompt; Claude hooks and tools are disabled. These CLI interfaces are experimental and may change as the providers update their tools.

Readings refresh on startup, every five minutes, after wake, when a local turn finishes, and on manual refresh. To display live `Working…` activity in the menu bar and popover without extra CLI requests, Gauge watches local lock, session-status, and run-state metadata in `~/.codex`, `~/.claude`, and `~/.gemini` (never reading credentials or storing conversation text). If a refresh fails, the previous reading stays visible with a failure notice and its original timestamp. Countdown expiry does not fabricate a refreshed quota. API-key accounts may not report subscription limits.

## Verify

```sh
swift test
swift run Gauge --diagnose
```

The diagnostic command performs real account-usage reads and prints only quota percentages or a status message. No credentials or account identifiers are printed.

## Release packaging

`scripts/build-app.sh` builds a Universal Binary (`arm64` + `x86_64`) at `dist/Gauge.app` with Launch at Login (`SMAppService`) enabled in the app footer. If a `Developer ID Application` certificate is present in Keychain (or passed via `GAUGE_SIGN_IDENTITY`), it signs with the Hardened Runtime and a secure timestamp; otherwise it falls back to ad-hoc signing for local use.

To produce signed, notarized, and stapled website downloads (`dist/Gauge-<version>.zip`, `dist/Gauge-<version>.dmg`, and a ready-to-publish Homebrew Cask at `dist/gauge.rb`):

```sh
xcrun notarytool store-credentials "gauge-notary" \
  --apple-id "you@smallcurrents.com" \
  --team-id "YOUR_TEAM_ID" \
  --password "app-specific-password"

GAUGE_VERSION=0.1.0 GAUGE_NOTARY_PROFILE=gauge-notary bash scripts/release-app.sh
```

Account selection remains future work.

## Design

Uses the `SmallCurrentsDesign` Swift package from `https://github.com/jforaker/small-currents-design.git`, pinned to v1.7.2 in `Package.swift`. Commit `Package.resolved` to retain the resolved revision. `swift build`, `swift test`, and `scripts/build-app.sh` fetch the dependency automatically; no sibling checkout or token symlink is required. Update the version in `Package.swift` and run `swift package resolve` to adopt a new release. Never edit generated tokens in Gauge.

Barlow, IBM Plex Mono, and Cutive Mono are bundled with their SIL Open Font Licenses. Paper and Night follow the system appearance. Colors use shared tokens, including `gaugeAccent`, `ochre`, `clay`, and `sand`. Verdict cutoffs match the design repo's `quotaThresholds`: above 50% remaining is good, 20–50% fair, below 20% poor. The template menu-bar glyph has a separate live dot reflecting the lowest reading across providers and windows. The wordmark dot stays in the Gauge accent. Existing motion and Reduce Motion behavior are unchanged.

The standalone app icon is built with `iconutil` from the PNGs in `Sources/Gauge/Resources/Icons/gauge.iconset`. Regenerate the menu-bar template images with `swift scripts/render-menubar-icon.swift`.

Render the actual SwiftUI panel in both appearances using live readings:

```sh
swift run Gauge --render-preview
```

Images are written to `.build/gauge-paper.png` and `.build/gauge-night.png`.

For deterministic verification without provider requests, use `--fixture 87`, `--fixture 40`, or `--fixture 10`. Add `--reduce-motion` to opt in to reduced motion without changing the macOS setting. Combine these with `--render-preview` to write Paper/Night captures of the actual SwiftUI popover to `docs/screenshots/`. Without `--render-preview`, fixtures run in the menu bar until quit. The override can only enable reduced motion; it cannot disable the system accessibility preference.
