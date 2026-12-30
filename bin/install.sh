#!/usr/bin/env bash
# Install these dotfiles: get Git and mise, then hand over to the dotfiles
# command of a temporary checkout. Runs standalone on stock macOS Bash 3.2.
set -euo pipefail

min_mise=2026.12.16
min_git=2.34.0 # SSH commit signing

usage() {
  cat <<'USAGE'
Usage: install.sh [options]

Inspect platform prerequisites for dotfiles installation.

Options:
  -h, --help               Show this help
USAGE
}

die() {
  echo "ERROR: $1" >&2
  exit "${2:-1}"
}

usage_error() {
  echo "ERROR: $1" >&2
  echo "See install.sh --help." >&2
  exit 2
}

# Succeed if version $1 is at least version $2.
version_at_least() {
  local IFS=. i
  # shellcheck disable=SC2206 # Split on dots.
  local have=($1) want=($2)
  for i in 0 1 2; do
    if [ "${have[i]:-0}" -gt "${want[i]:-0}" ]; then return 0; fi
    if [ "${have[i]:-0}" -lt "${want[i]:-0}" ]; then return 1; fi
  done
}

# The first dotted number in the output of a command.
version_of() {
  { "$@" 2>/dev/null || true; } | sed -n 's/^[^0-9]*\([0-9][0-9]*\.[0-9][0-9.]*\).*/\1/p' | sed -n '1s/\.$//;1p'
}

detect_platform() {
  arch=$(uname -m)
  wsl=
  manager=
  case "$(uname -s)" in
  Darwin)
    os=macos
    system="macOS $(sw_vers -productVersion 2>/dev/null || true)"
    if command -v brew >/dev/null; then manager=brew; fi
    ;;
  Linux)
    os=linux
    # shellcheck source=/dev/null
    system=$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-Linux}") || system=Linux
    if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2>/dev/null; then wsl=" in WSL"; fi
    local name
    for name in pacman apt-get dnf; do
      if command -v "$name" >/dev/null; then
        manager=$name
        break
      fi
    done
    ;;
  *) die "$(uname -s) is not supported. On Windows, use install.ps1." ;;
  esac
}

# Find tools that a fresh install puts outside the PATH of this shell.
refresh_path() {
  local dir
  for dir in /opt/homebrew/bin /usr/local/bin "$HOME/.local/bin" "${MISE_INSTALL_PATH:+${MISE_INSTALL_PATH%/*}}"; do
    [ -n "$dir" ] && [ -d "$dir" ] || continue
    case ":$PATH:$dir" in
    *":$dir:"*) ;;
    # Before /usr/bin, where macOS has its git placeholder.
    *:/opt/homebrew/bin) PATH=$dir:$PATH ;;
    *) PATH=$PATH:$dir ;;
    esac
  done
  export PATH
  hash -r
}

# macOS ships a git that only offers to install the command line tools.
git_version() {
  local path
  path=$(command -v git) || return 0
  if [ "$os" = macos ] && [ "$path" = /usr/bin/git ] && ! xcode-select -p >/dev/null 2>&1; then return 0; fi
  version_of git --version
}

mise_version() {
  command -v mise >/dev/null || return 0
  MISE_NO_CONFIG=1 version_of mise --version
}

# Name the package manager that owns a file, or nothing.
owner_of() {
  if [ "$manager" = pacman ] && pacman -Qoq "$1" >/dev/null 2>&1; then
    echo pacman
  elif [ "$manager" = apt-get ] && dpkg -S "$1" >/dev/null 2>&1; then
    echo apt-get
  elif [ "$manager" = dnf ] && rpm -qf "$1" >/dev/null 2>&1; then
    echo dnf
  elif [ "$manager" = brew ] && [ -L "$1" ]; then
    case $(readlink "$1") in *Cellar/*) echo brew ;; esac
  fi
}

# Decide what to install, and how: the steps are shown to the user.
plan_prerequisites() {
  local version
  brew_step=
  git_step=
  mise_step=

  if [ "$os" = macos ] && [ -z "$manager" ]; then
    brew_step="the official installer from https://brew.sh, with Apple's command line tools"
    manager=brew
  fi

  version=$(git_version)
  git_text="Git $version"
  if [ -z "$version" ] || ! version_at_least "$version" "$min_git"; then
    git_text="Git ${version:-missing}, needs $min_git or newer"
    case $manager in
    pacman) git_step="pacman -Syu git, which also upgrades the installed packages" ;;
    apt-get) git_step="apt-get install git curl ca-certificates" ;;
    dnf) git_step="dnf install git curl" ;;
    brew) git_step="brew install git" ;;
    *) die "$git_text. Install it with the package manager of this system, then rerun." ;;
    esac
  fi

  version=$(mise_version)
  mise_text="mise $version"
  mise_owner=
  if [ -z "$version" ]; then
    mise_text="mise missing, needs $min_mise or newer"
    mise_step="the official installer from https://mise.run"
  elif ! version_at_least "$version" "$min_mise"; then
    mise_text="mise $version, needs $min_mise or newer"
    mise_owner=$(owner_of "$(command -v mise)")
    case $mise_owner in
    pacman) mise_step="pacman -Syu mise, which also upgrades the installed packages" ;;
    apt-get) mise_step="apt-get install --only-upgrade mise" ;;
    dnf) mise_step="dnf upgrade mise" ;;
    brew) mise_step="brew upgrade mise" ;;
    *)
      mise_owner=self
      mise_step="mise self-update"
      ;;
    esac
  fi

  if [ -n "$mise_step" ] && [ -z "$git_step" ] && ! command -v curl >/dev/null && ! command -v wget >/dev/null; then
    die "curl is missing. Install it with the package manager of this system, then rerun."
  fi
}

main() {
  case ${1:-} in
  -h | --help)
    usage
    exit 0
    ;;
  "") ;;
  *) usage_error "Unknown option: $1" ;;
  esac
  refresh_path
  detect_platform
  plan_prerequisites
  echo "$system ($arch)$wsl: $brew_step $mise_text"
}

{
  main "$@"
  exit
}
