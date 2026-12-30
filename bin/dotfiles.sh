#!/usr/bin/env bash
# The dotfiles command: check what mise is about to change, then let it.
# Runs on stock macOS Bash 3.2. See dotfiles --help.
# shellcheck disable=SC2016,SC2088 # jq variables, and literal tildes.
set -euo pipefail

min_mise=2026.12.16
# The same versions as conf.d/cli-tools, for machines that do not have them yet.
gum_version=2.0.2

usage() {
  cat <<'USAGE'
Usage: dotfiles [command] [options]

Commands:
  purpose                  Print the saved purpose of this machine
  purpose personal|work    Save a new purpose for this machine
  logs                     Show the summary of the last operation

Options:
  --yes                    Run without asking; fails if a conflict needs a decision
  --plain                  Use plain prompts instead of Gum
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

cancelled() {
  echo "Cancelled. ${1:-Nothing was changed.}" >&2
  exit 130
}

# Sets gum for prompts, or leaves it empty for plain ones. Downloads it only
# with "install", because every other command must work offline.
find_gum() {
  gum=
  [ -n "$interactive" ] && [ -z "$plain" ] && [ "${TERM:-dumb}" != dumb ] || return 0
  if [ "${1:-}" != install ] && ! bare where "gum@$gum_version" >/dev/null 2>&1; then return 0; fi
  gum=$(bare exec "gum@$gum_version" -- sh -c 'command -v gum') || gum=
  [ -n "$gum" ] || return 0
  [ -z "${NO_COLOR:-}" ] || return 0
  # Kanagawa Wave
  export GUM_CHOOSE_HEADER_FOREGROUND="#7E9CD8" GUM_CHOOSE_CURSOR_FOREGROUND="#E6C384"
  export GUM_CHOOSE_ITEM_FOREGROUND="#DCD7BA" GUM_CHOOSE_SELECTED_FOREGROUND="#98BB6C"
  export GUM_CONFIRM_PROMPT_FOREGROUND="#7E9CD8"
  export GUM_CONFIRM_SELECTED_FOREGROUND="#1F1F28" GUM_CONFIRM_SELECTED_BACKGROUND="#98BB6C"
  export GUM_CONFIRM_UNSELECTED_FOREGROUND="#DCD7BA" GUM_CONFIRM_UNSELECTED_BACKGROUND="#2A2A37"
}

heading() {
  if [ -n "$gum" ]; then
    if [ -n "${NO_COLOR:-}" ]; then "$gum" style --bold "$1"; else "$gum" style --bold --foreground "#957FB8" "$1"; fi
  else
    echo "$1"
  fi
}

# Return 1 for no. An interrupt or a closed terminal stops the command.
confirm() {
  local answer status=0
  if [ -n "$gum" ]; then
    "$gum" confirm --default=false "$1" || status=$?
    [ "$status" -le 1 ] || cancelled "${2:-}"
    return "$status"
  fi
  printf '%s [y/N] ' "$1"
  read -r answer || cancelled "${2:-}"
  case $answer in
  [Yy] | [Yy][Ee][Ss]) ;;
  *) return 1 ;;
  esac
}

# Sets choice to the number of the chosen option.
choose() {
  local header=$1 option answer i=0
  shift
  if [ -n "$gum" ]; then
    answer=$("$gum" choose --header "$header" "$@") || cancelled
    for option in "$@"; do
      i=$((i + 1))
      if [ "$option" = "$answer" ]; then
        choice=$i
        return
      fi
    done
    cancelled
  fi
  echo "$header"
  for option in "$@"; do
    i=$((i + 1))
    echo "  $i. $option"
  done
  while :; do
    printf 'Number [1-%s]: ' "$i"
    read -r answer || cancelled
    case $answer in
    "") cancelled ;;
    0* | *[!0-9]*) continue ;;
    esac
    if [ "$answer" -le "$i" ]; then
      choice=$answer
      return
    fi
  done
}

# Stop unless this command may change something without or with questions.
need_consent_source() {
  [ -n "$interactive$yes" ] || usage_error "No terminal for questions. Use --yes to run unattended."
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

purpose_tool() {
  PATH=${mise%/*}:$PATH MISE_CONFIG_DIR=$config bash "$tools/conf.d/base/purpose.sh" "$@"
}

# Sets purpose and environments, from --purpose, the saved purpose or a question.
resolve_purpose() {
  local status=0
  purpose=$purpose_option
  if [ -z "$purpose" ] && [ "$destination" = checkout ]; then
    purpose=$(purpose_tool read 2>/dev/null) || status=$?
    case $status in
    0 | 3 | 4) ;;
    *) purpose_tool read >/dev/null || die "Cannot read the saved purpose." "$status" ;;
    esac
  fi
  if [ -z "$purpose" ]; then
    [ -n "$interactive" ] || die "No single purpose is saved. Add --purpose personal or --purpose work." 2
    choose "What is this machine for?" Personal Work
    if [ "$choice" = 1 ]; then purpose=personal; else purpose=work; fi
  fi
  select_environments
}

select_environments() {
  environments=$purpose
  if [ "$destination" = checkout ]; then
    environments=$(purpose_tool select "$purpose") || die "Cannot read the saved environments."
  fi
}

command_purpose() {
  if [ -z "$argument" ]; then
    resolve_purpose
    heading "Dotfiles: $(platform), $purpose"
    echo "$purpose ($environments)"
    return
  fi
  need_consent_source
  if confirm "Change purpose to $argument?"; then
    purpose=$argument
    select_environments
    purpose_tool save "$purpose"
  fi
}

command_logs() {
  if [ -f "$state/last-run.log" ]; then
    cat "$state/last-run.log"
  else
    echo "No operation has been recorded yet."
  fi
}

valid_purpose() {
  case $1 in personal | work) ;; *) usage_error "Unknown purpose: ${1:-(empty)}. Choose personal or work." ;; esac
}

set_purpose_option() {
  [ -z "$purpose_option" ] || usage_error "--purpose is given twice"
  valid_purpose "$1"
  purpose_option=$1
}

parse_arguments() {
  command=
  argument=
  while [ "$#" -gt 0 ]; do
    case $1 in
    -h | --help)
      usage
      exit 0
      ;;
    --plain) plain=1 ;;
    --yes) yes=1 ;;
    --purpose)
      [ "$#" -gt 1 ] || usage_error "--purpose needs personal or work"
      shift
      set_purpose_option "$1"
      ;;
    --purpose=*) set_purpose_option "${1#*=}" ;;
    -*) usage_error "Unknown option: $1" ;;
    *)
      if [ -z "$command" ]; then
        command=$1
      elif [ -z "$argument" ]; then
        argument=$1
      else
        usage_error "Unexpected argument: $1"
      fi
      ;;
    esac
    shift
  done
  case $command in
  purpose) [ -z "$argument" ] || valid_purpose "$argument" ;;
  "" | logs) [ -z "$argument" ] || usage_error "Unexpected argument: $argument" ;;
  *) usage_error "Unknown command: $command" ;;
  esac
  [ -z "$purpose_option" ] || usage_error "--purpose does not apply here. Use: dotfiles purpose $purpose_option"
}

main() {
  plain=
  yes=
  purpose_option=
  parse_arguments "$@"
  [ -n "${HOME:-}" ] && [ -d "$HOME" ] || die "HOME is not a directory"
  config=${MISE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/mise}
  config=${config%/}
  case $config in /*) ;; *) die "The mise configuration directory must be an absolute path" ;; esac
  state=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles
  tools=$config
  destination=checkout
  gum=
  purpose=
  environments=
  unset MISE_ENV
  interactive=
  case ${CI:-} in
  "" | false | 0) if [ -t 0 ] && [ -t 1 ] && [ -z "$yes" ]; then interactive=1; fi ;;
  esac
  if [ -z "$command" ]; then
    usage
    exit 0
  fi
  find_mise
  case $command in
  logs) command_logs ;;
  purpose)
    need_mise
    find_gum
    command_purpose
    ;;
  esac
}

# Bash reads this block completely before running it, because an update
# replaces this file.
{
  main "$@"
  exit
}
