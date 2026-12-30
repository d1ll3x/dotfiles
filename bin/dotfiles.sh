#!/usr/bin/env bash
# The dotfiles command: check what mise is about to change, then let it.
# Runs on stock macOS Bash 3.2. See dotfiles --help.
# shellcheck disable=SC2016,SC2088 # jq variables, and literal tildes.
set -euo pipefail

min_mise=2026.12.16

usage() {
  cat <<'USAGE'
Usage: dotfiles [command] [options]

Commands:
  logs                     Show the summary of the last operation

Options:
  -h, --help               Show this help
USAGE
}

die() {
  echo "dotfiles: $1" >&2
  exit "${2:-1}"
}

usage_error() {
  echo "dotfiles: $1" >&2
  exit 2
}

in_wsl() { [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2>/dev/null; }

platform() {
  local name wsl=
  if [ "$(uname -s)" = Darwin ]; then
    name="macOS $(sw_vers -productVersion 2>/dev/null)" || name=macOS
  else
    # shellcheck source=/dev/null
    name=$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-Linux}") || name=Linux
    if in_wsl; then wsl=" in WSL"; fi
  fi
  echo "$name$wsl ($(uname -m))"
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

find_mise() {
  local path
  for path in "$(command -v mise || true)" "${MISE_INSTALL_PATH:-}" "$HOME/.local/bin/mise" /opt/homebrew/bin/mise /usr/local/bin/mise; do
    if [ -n "$path" ] && [ -x "$path" ]; then
      mise=$path
      mise_version=$(bare --version 2>/dev/null | sed -n '1s/^\([0-9.]*\).*/\1/p')
      return 0
    fi
  done
  mise=
  mise_version=
}

# Run mise without any configuration, and without its hint about platform files.
bare() { MISE_NO_CONFIG=1 MISE_AUTO_ENV=false "$mise" "$@"; }

need_mise() {
  [ -n "$mise" ] || die "mise is missing. Run the installer again: https://github.com/d1ll3x/dotfiles"
  version_at_least "${mise_version:-0}" "$min_mise" ||
    die "mise $mise_version is too old, needs $min_mise. Update it with your package manager or mise self-update."
}

command_logs() {
  if [ -f "$state/last-run.log" ]; then
    cat "$state/last-run.log"
  else
    echo "No operation has been recorded yet."
  fi
}

parse_arguments() {
  command=
  while [ "$#" -gt 0 ]; do
    case $1 in
    -h | --help)
      usage
      exit 0
      ;;
    -*) usage_error "Unknown option: $1" ;;
    *)
      if [ -z "$command" ]; then
        command=$1
      else
        usage_error "Unexpected argument: $1"
      fi
      ;;
    esac
    shift
  done
  case $command in
  "" | logs) ;;
  *) usage_error "Unknown command: $command" ;;
  esac
}

main() {
  parse_arguments "$@"
  [ -n "${HOME:-}" ] && [ -d "$HOME" ] || die "HOME is not a directory"
  state=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles
  if [ -z "$command" ]; then
    usage
    exit 0
  fi
  find_mise
  case $command in
  logs) command_logs ;;
  *)
    need_mise
    die "Unsupported command on $(platform): $command"
    ;;
  esac
}

# Bash reads this block completely before running it, because an update
# replaces this file.
{
  main "$@"
  exit
}
