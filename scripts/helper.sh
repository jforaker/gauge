#!/usr/bin/env bash

set -euo pipefail

readonly cyan='\033[36m'
readonly green='\033[32m'
readonly yellow='\033[33m'
readonly bold='\033[1m'
readonly reset='\033[0m'
readonly rule='──────────────────────────────────────────────────────────────'

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

heading() {
  printf '\n%b%b%s%b\n' "$bold" "$cyan" "$1" "$reset"
}

command_line() {
  printf '  %b%-42s%b %s\n' "$cyan" "$1" "$reset" "${2:-}"
}

terminal_line() {
  printf '  %b%-12s%b%b%s%b\n' "$green" "Terminal $1" "$reset" "$cyan" "$2" "$reset"
  if [[ -n "${3:-}" ]]; then
    printf '              %s\n' "$3"
  fi
}

note() {
  printf '  %b%s%b\n' "$yellow" "$1" "$reset"
}

file_status() {
  local file="$1"
  if [[ -f "$file" ]]; then
    printf '  %-20s %bpresent%b\n' "$file" "$green" "$reset"
  else
    printf '  %-20s %bmissing%b\n' "$file" "$yellow" "$reset"
  fi
}

heading 'GAUGE · quick start'
printf '%s\n' "$rule"
cat <<'GUIDE'
  Run these commands from the repository root. Gauge is a native Swift macOS
  menu bar app. SwiftPM fetches its pinned design dependency automatically.
GUIDE

heading 'Run locally'
command_line 'swift run Gauge' 'Build and launch the menu bar app.'
command_line 'swift run Gauge --diagnose' 'Read live account usage and print quota status.'
command_line 'codex login' 'Sign in to the Codex CLI.'
command_line 'claude auth login' 'Sign in to the Claude CLI.'
command_line 'agy' 'Launch and sign in to the Antigravity CLI.'

heading 'Build and verify'
command_line 'swift build' 'Build Gauge and resolve package dependencies.'
command_line 'swift test' 'Run the test suite.'
command_line 'bash scripts/build-app.sh' 'Build a universal standalone app at dist/Gauge.app.'
command_line 'open dist/Gauge.app' 'Open the standalone app.'
command_line 'bash scripts/release-app.sh' 'Notarize, staple, and package .zip, .dmg, and Homebrew Cask.'

heading 'Preview and design'
command_line 'swift run Gauge --render-preview' 'Capture the live panel in Paper and Night appearances.'
command_line 'swift run Gauge --fixture 87' 'Run with deterministic sample usage (also 40 or 10).'
command_line 'swift run Gauge --fixture 87 --reduce-motion' 'Preview reduced motion without changing system settings.'
command_line 'swift run Gauge --fixture 87 --render-preview' 'Capture fixture previews in docs/screenshots/.'
command_line 'swift scripts/render-menubar-icon.swift' 'Regenerate menu bar template images.'
command_line 'swift scripts/render-architecture.swift' 'Regenerate architecture SVGs and PNGs in docs/.'

heading 'When something is off'
cat <<'GUIDE'
  Gauge runs the Codex, Claude, and Antigravity CLIs as your macOS user and
  reuses their existing sign-ins. If a provider is missing or signed out,
  install its CLI and run the matching login command above. Finder does not
  inherit custom CODEX_HOME or CLAUDE_CONFIG_DIR values set only in shell
  startup files.

  The diagnostic command performs real usage reads. It prints quota percentages
  or a status message, never credentials or account identifiers. See README.md
  for launch environment, refresh behavior, and provider interface details.
GUIDE

heading 'Project files'
file_status 'Package.swift'
file_status 'Package.resolved'
file_status 'scripts/build-app.sh'
file_status 'scripts/release-app.sh'
printf '\n'
