#!/usr/bin/env bash
# Install these dotfiles: get Git and mise, then hand over to the dotfiles
# command of a temporary checkout. Runs standalone on stock macOS Bash 3.2.
set -euo pipefail

min_mise=2026.12.16
min_git=2.34.0 # SSH commit signing

usage() {
  cat <<'USAGE'
Usage: install.sh [options]

Set up this machine with d1ll3x/dotfiles, or repair and update an existing setup.

Options:
  --purpose personal|work  Purpose of this machine (required with --yes)
  --yes                    Unattended: never prompt, stop where consent is missing
  --backup-config          Allow moving an unrelated mise configuration to a backup
  --force-dotfiles         Allow replacing conflicting files after backing them up
  --plain                  Plain text prompts and output
  -h, --help               Show this help

Environment:
  DOTFILES_REPO            Another repository: owner/name or a Git URL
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

# Fail before any change if a system package manager cannot get root.
check_privileges() {
  case "$brew_step $git_step $mise_step" in
  *brew.sh* | *pacman* | *apt-get* | *dnf*) ;;
  *) return 0 ;;
  esac
  [ "$(id -u)" -ne 0 ] || return 0
  command -v sudo >/dev/null || die "Installing packages needs root, and sudo is missing. Install them as root, then rerun."
  sudo="sudo"
  if [ -n "$yes" ]; then
    sudo -n true 2>/dev/null || die "Installing packages needs a sudo password. Run sudo -v first, or rerun in a terminal without --yes."
    sudo="sudo -n"
  fi
}

fetch() {
  if command -v curl >/dev/null; then
    curl -fsSL "$1" -o "$2" || die "Cannot download $1"
  else
    wget -qO "$2" "$1" || die "Cannot download $1"
  fi
  [ -s "$2" ] || die "Empty download from $1"
}

install_homebrew() {
  fetch https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh "$work/homebrew.sh"
  env ${yes:+NONINTERACTIVE=1} /bin/bash "$work/homebrew.sh"
}

# shellcheck disable=SC2086 # sudo is empty as root, or a command with options.
install_git() {
  case $manager in
  pacman) $sudo pacman -Syu --needed --noconfirm git ;;
  apt-get)
    $sudo apt-get update
    $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y git curl ca-certificates
    ;;
  dnf) $sudo dnf install -y git curl ;;
  brew) brew install git ;;
  esac
}

# shellcheck disable=SC2086 # sudo is empty as root, or a command with options.
install_mise() {
  case $mise_owner in
  pacman) $sudo pacman -Syu --needed --noconfirm mise ;;
  apt-get)
    $sudo apt-get update
    $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade mise
    ;;
  dnf) $sudo dnf upgrade -y --refresh mise ;;
  brew) brew upgrade mise ;;
  self) MISE_NO_CONFIG=1 mise self-update --yes ;;
  *)
    fetch https://mise.run "$work/mise.sh"
    sh "$work/mise.sh"
    ;;
  esac
}

install_prerequisites() {
  local version
  if [ -n "$brew_step" ]; then
    install_homebrew || die "Installing Homebrew failed. See https://brew.sh"
    refresh_path
    command -v brew >/dev/null || die "Homebrew is still missing after the installation. See https://brew.sh"
  fi
  if [ -n "$git_step" ]; then
    install_git || die "Installing Git failed."
    refresh_path
    version=$(git_version)
    version_at_least "${version:-0}" "$min_git" ||
      die "Git ${version:-is still missing} after the installation, needs $min_git or newer."
  fi
  if [ -n "$mise_step" ]; then
    install_mise || die "Installing mise failed. See https://mise.jdx.dev/installing-mise.html"
    refresh_path
    version=$(mise_version)
    version_at_least "${version:-0}" "$min_mise" ||
      die "mise ${version:-is still missing} after the installation, needs $min_mise or newer. See https://mise.jdx.dev/installing-mise.html"
  fi
}

confirm() {
  local answer
  printf '%s [y/N] ' "$1"
  read -r answer || answer=
  case $answer in
  [Yy] | [Yy][Ee][Ss]) ;;
  *) die "Cancelled. Nothing was changed." 130 ;;
  esac
}

parse_arguments() {
  yes=
  local purpose=
  while [ "$#" -gt 0 ]; do
    case $1 in
    -h | --help)
      usage
      exit 0
      ;;
    --yes) yes=1 ;;
    --plain | --backup-config | --force-dotfiles) ;;
    --purpose)
      [ "$#" -gt 1 ] || usage_error "--purpose needs personal or work"
      [ -z "$purpose" ] || usage_error "--purpose is given twice"
      shift
      purpose=${1:-empty}
      ;;
    --purpose=*)
      [ -z "$purpose" ] || usage_error "--purpose is given twice"
      purpose=${1#*=}
      purpose=${purpose:-empty}
      ;;
    *) usage_error "Unknown argument: $1" ;;
    esac
    shift
  done
  case $purpose in
  personal | work) ;;
  "") [ -z "$yes" ] || usage_error "--yes needs --purpose personal or --purpose work" ;;
  *) usage_error "Unknown purpose: $purpose. Choose personal or work." ;;
  esac
}

# Clone into the work directory, and export the repository for the dotfiles command.
get_candidate() {
  local repo=${DOTFILES_REPO:-d1ll3x/dotfiles} url ref=
  url=${repo%%\?ref=*}
  case $repo in *\?ref=*) ref=${repo#*\?ref=} ;; esac
  if [[ $url =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then url=https://github.com/${url%.git}.git; fi
  export DOTFILES_REPO="$url${ref:+?ref=$ref}"

  echo "Getting the dotfiles..."
  if [ -n "$yes" ]; then export GIT_TERMINAL_PROMPT=0; fi
  git clone --quiet ${ref:+--branch "$ref"} "$url" "$work/dotfiles" || die "Cannot clone the dotfiles repository."
  [ -f "$work/dotfiles/bin/dotfiles.sh" ] || die "The repository has no bin/dotfiles.sh."
}

main() {
  parse_arguments "$@"
  [ -n "${HOME:-}" ] && [ -d "$HOME" ] || die "HOME is not a directory"

  # When this script arrives on stdin, answers come from the terminal.
  if [ -z "$yes" ] && [ ! -t 0 ]; then
    if [ -t 1 ] && { : </dev/tty; } 2>/dev/null; then
      exec </dev/tty
    else
      usage_error "No terminal for questions. Use --yes with --purpose personal or work."
    fi
  fi

  sudo=
  detect_platform
  refresh_path
  plan_prerequisites

  echo "Dotfiles installer"
  echo "  System: $system$wsl ($arch)"
  if [ -n "$brew_step" ]; then
    echo "  Homebrew missing"
    echo "    Will use: $brew_step"
  fi
  echo "  $git_text"
  [ -z "$git_step" ] || echo "    Will use: $git_step"
  echo "  $mise_text"
  [ -z "$mise_step" ] || echo "    Will use: $mise_step"

  work=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-install.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP

  if [ -n "$brew_step$git_step$mise_step" ]; then
    check_privileges
    [ -n "$yes" ] || confirm "Install these requirements?"
    install_prerequisites
  fi

  get_candidate
  local status=0
  bash "$work/dotfiles/bin/dotfiles.sh" install "$work/dotfiles" "$@" || status=$?
  exit "$status"
}

# Bash reads this block completely before running it, also from stdin.
{
  main "$@"
  # shellcheck disable=SC2317 # main exits itself.
  exit
}
