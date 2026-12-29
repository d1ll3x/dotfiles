#!/usr/bin/env bash
# The dotfiles command: check what mise is about to change, then let it.
# Runs on stock macOS Bash 3.2. See dotfiles --help.
# shellcheck disable=SC2016,SC2088 # jq variables, and literal tildes.
set -euo pipefail

min_mise=2026.12.16
# The same versions as conf.d/cli-tools, for machines that do not have them yet.
gum_version=2.0.2
jq_version=1.8.2

usage() {
  cat <<'USAGE'
Usage: dotfiles [command] [options]

Commands:
  apply                    Apply the local configuration
  update                   Get the latest configuration and apply it
  upgrade                  Update, and upgrade packages and tools within their pins
  preview                  Show what apply would change, without changing anything
  status                   Show the state of this machine and its managed files
  doctor                   Check the setup and explain how to fix it
  purpose                  Print the saved purpose of this machine
  purpose personal|work    Change the purpose, then offer to apply it
  logs                     Show the summary of the last operation

Without a command, a terminal gets a menu.

Options:
  --purpose personal|work  Purpose to save when applying
  --yes                    Unattended: never prompt, stop where consent is missing
  --force-dotfiles         Allow replacing conflicting files after backing them up
  --plain                  Plain text prompts and output
  -h, --help               Show this help

Exit status: 0 on success, 2 on usage errors, 130 if cancelled, or the status
of the command that failed.

Environment:
  NO_COLOR                 Disable colours
  DOTFILES_REPO            Another repository: owner/name or a Git URL
USAGE
}

die() {
  echo "ERROR: $1" >&2
  log "Error: $1"
  exit "${2:-1}"
}

usage_error() {
  echo "ERROR: $1" >&2
  echo "See dotfiles --help." >&2
  exit 2
}

cancelled() {
  echo "Cancelled. ${1:-Nothing was changed.}" >&2
  log "Cancelled by the user"
  exit 130
}

# Show a path below the home directory with a tilde.
short() {
  case $1 in
  "$HOME"/*) printf '~/%s\n' "${1#"$HOME"/}" ;;
  *) printf '%s\n' "$1" ;;
  esac
}

exists() { [ -e "$1" ] || [ -L "$1" ]; }

# --- Summary of the last operation. Only fixed text, paths and versions: no
# command output, prompt answers or remote URLs.

log_start() {
  log_file=$state/last-run.log
  mkdir -p "$state"
  # A new file, so that a reader keeps the previous summary.
  rm -f "$log_file"
  (umask 077 && : >"$log_file")
  {
    echo "Operation: $1"
    echo "Started: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "System: $(platform)"
  } >>"$log_file"
}

log() {
  [ -n "$log_file" ] || return 0
  printf '%s  %s\n' "$(date -u +%H:%M:%SZ)" "$1" >>"$log_file"
}

# shellcheck disable=SC2329 # The exit trap.
finish() {
  local status=$?
  trap - EXIT
  trap '' INT TERM HUP
  set +e
  [ "$status" -eq 0 ] || restore_files
  if [ -n "$log_file" ]; then
    {
      case $status in
      0) echo "Result: completed" ;;
      129 | 130 | 143) echo "Result: stopped before it completed" ;;
      *) echo "Result: failed with status $status" ;;
      esac
      echo "Finished: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    } >>"$log_file"
  fi
  [ -z "$work" ] || rm -rf "$work"
  exit "$status"
}

# --- Terminal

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

# --- Platform and tools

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

# Sets jq. Commands that only read leave it empty rather than download it.
find_jq() {
  if jq=$(bare where "jq@$jq_version" 2>/dev/null) && [ -x "$jq/jq" ]; then
    jq=$jq/jq
  elif ! jq=$(command -v jq) || ! "$jq" -n 1 >/dev/null 2>&1; then
    jq=
    [ "${1:-}" = install ] || return 0
    # Not into the data directory: nothing is approved yet.
    jq=$(MISE_DATA_DIR=$work/data bare exec "jq@$jq_version" -- sh -c 'command -v jq') ||
      die "jq is missing and cannot be downloaded."
  fi
}

# Run mise on the real configuration, from home, with the selected environments.
live() {
  (cd "$HOME" && exec env MISE_AUTO_ENV=1 "$mise" ${environments:+-E "$environments"} "$@")
}

# Run mise as a new shell would, with only what is saved on this machine.
fresh() {
  (cd "$HOME" && exec env -u MISE_AUTO_ENV "$mise" "$@")
}

# --- Purpose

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

# --- Repository

# Reduce the forms of a repository address to one, without credentials.
repository_id() {
  local url=${1%%\?ref=*}
  url=${url%/}
  url=${url%.git}
  case $url in
  file://*) url=${url#file://} ;;
  *://*)
    url=${url#*://}
    case ${url%%/*} in *@*) url=${url#*@} ;; esac
    ;;
  gh:*) url=github.com/${url#gh:} ;;
  /* | .*) ;;
  *@*:*)
    url=${url#*@}
    url=${url%%:*}/${url#*:}
    ;;
  */*) url=github.com/$url ;;
  esac
  case $url in
  [Gg][Ii][Tt][Hh][Uu][Bb].[Cc][Oo][Mm]/*) url=$(printf '%s' "$url" | tr '[:upper:]' '[:lower:]') ;;
  esac
  printf '%s\n' "$url"
}

# Sets destination: empty, checkout (of our repository) or unrelated.
inspect_destination() {
  local top origin
  destination=unrelated
  if ! exists "$config" || { [ -d "$config" ] && [ -z "$(ls -A "$config")" ]; }; then
    destination=empty
    return
  fi
  top=$(git -C "$config" rev-parse --show-toplevel 2>/dev/null) || return 0
  [ "$top" = "$(cd "$config" && pwd -P)" ] || return 0
  # The raw value: git remote get-url applies insteadOf rules.
  origin=$(git -C "$config" config --get remote.origin.url) || return 0
  [ "$(repository_id "$origin")" = "$(repository_id "$repository")" ] || return 0
  destination=checkout
}

need_checkout() {
  [ -f "$config/conf.d/base/purpose.sh" ] ||
    die "$(short "$config") does not hold these dotfiles. Run the installer: https://github.com/d1ll3x/dotfiles"
}

need_our_origin() {
  [ "$destination" = checkout ] ||
    die "$(short "$config") is not a checkout of $(repository_id "$repository"). Set DOTFILES_REPO to use another repository."
}

# Build the result of an update in a copy, with the local changes of the checkout.
prepare_update() {
  [ -d "$config/.git" ] && [ ! -L "$config/.git" ] ||
    die "$(short "$config") is a linked Git worktree. Update it with Git, then run dotfiles apply."
  candidate=$work/candidate
  mkdir "$candidate"
  cp -pPR "$config/." "$candidate"
  git -C "$candidate" rev-parse --verify --quiet '@{upstream}' >/dev/null ||
    die "The checkout has no upstream branch. In $(short "$config"), run git switch main."
  echo "Checking for updates..."
  git -C "$candidate" -c gc.auto=0 fetch --quiet || die "Cannot fetch the dotfiles repository."
  git -C "$candidate" -c core.hooksPath=/dev/null merge --quiet --ff-only '@{upstream}' >"$work/merge" 2>&1 || {
    cat "$work/merge" >&2
    die "The update does not fit on the local changes. Commit, stash or push them in $(short "$config"), then rerun."
  }
}

# --- Review: what a configuration changes on this machine

# Run mise on the configuration under review, without writing to the state of
# this machine. Saved answers are copied, because templates use them.
inspect() {
  local directory=$HOME
  [ "$reviewed" = "$config" ] || directory=$work/empty
  # Another home or directory must not turn ~/.config/mise into a project.
  (cd "$directory" && exec env MISE_CONFIG_DIR="$reviewed" MISE_STATE_DIR="$work/state" MISE_AUTO_ENV=1 \
    MISE_CEILING_PATHS="$work${MISE_CEILING_PATHS:+:$MISE_CEILING_PATHS}" \
    "$mise" ${environments:+-E "$environments"} "$@" </dev/null 2>"$work/errors") || {
      cat "$work/errors" >&2
      return 1
    }
}

# Print one setting of a [dotfiles] entry as JSON, or nothing.
entry_setting() {
  bare config get --file "$1" "dotfiles.\"$2\".$3" </dev/null 2>/dev/null || true
}

# Print the first parent below home that would block a file, or redirect it to
# another place. A link above our own directories, such as ~/.local on another
# disk, is part of the setup of this machine.
blocked_parent() {
  local rest=${1#"$HOME"/} directory=$HOME
  while [ "${rest#*/}" != "$rest" ]; do
    directory=$directory/${rest%%/*}
    rest=${rest#*/}
    if [ -L "$directory" ]; then
      case "$config/|$state/|$data/" in
      "$directory"/* | *"|$directory"/*) ;;
      *)
        echo "$directory"
        return
        ;;
      esac
    elif [ ! -e "$directory" ]; then
      return
    elif [ ! -d "$directory" ]; then
      echo "$directory"
      return
    fi
  done
}

# Succeed if a link points into the configuration, so that it holds no data.
is_managed_link() {
  local value
  [ -n "$trust_links" ] && value=$(readlink "$1") || return 1
  case $value in
  /*) ;;
  *) value=$(cd "${1%/*}" && pwd -P)/$value ;;
  esac
  case $value in "$config"/* | "$config_real"/*) ;; *) return 1 ;; esac
}

# Record one file as: state, tab, path.
classify() {
  local path=$1 mode=$2 mise_state=$3 parent
  parent=$(blocked_parent "$path") || exit 1
  if [ -n "$parent" ]; then
    printf 'conflict\t%s\n' "$parent" >>"$work/files"
  elif ! exists "$path"; then
    # A template without output has nothing to create.
    [ "$mode/$mise_state" = template/applied ] || printf 'create\t%s\n' "$path" >>"$work/files"
  elif [ "$mode" = symlink ]; then
    if [ -L "$path" ] && is_managed_link "$path"; then
      if [ "$path" -ef "$config/$4" ]; then
        printf 'unchanged\t%s\n' "$path" >>"$work/files"
      else
        printf 'update\t%s\n' "$path" >>"$work/files"
      fi
    else
      printf 'conflict\t%s\n' "$path" >>"$work/files"
    fi
  elif [ "$mise_state" = applied ]; then
    printf 'unchanged\t%s\n' "$path" >>"$work/files"
  elif { [ -L "$path" ] && is_managed_link "$path"; } || grep -qxF -- "$path" "$work/pristine"; then
    printf 'update\t%s\n' "$path" >>"$work/files"
  else
    printf 'conflict\t%s\n' "$path" >>"$work/files"
  fi
}

# List every file of the reviewed configuration. mise reports a directory as one
# entry, so expand it like mise does and compare the count with its dry run.
list_files() {
  local target mode mise_state source source_config path relative excludes pattern name count expected
  inspect dotfiles status --json >"$work/dotfiles.json" || die "mise cannot read the managed files."
  "$jq" -e '(.files | type == "array" and length > 0) and (.edits // [] | length == 0)' "$work/dotfiles.json" >/dev/null ||
    die "Unsupported dotfiles configuration: cannot list every file it changes."
  "$jq" -r '.files[] | [.target, .mode, .state, .origin.source, .origin.config | . // "-"] | @tsv' \
    "$work/dotfiles.json" >"$work/entries"
  HOME=$work/empty inspect dotfiles apply --dry-run >"$work/dry-run" || die "mise cannot preview the managed files."
  cat "$work/errors" >>"$work/dry-run"

  while IFS=$'\t' read -r target mode mise_state source source_config; do
    case $target/ in */../* | */./* | *//?*) die "Unsupported target: $target" ;; esac
    case $target$source in *\\*) die "Unsupported file name: $target" ;; esac
    case $target in
    "~/"?*) path=$HOME/${target#"~/"} ;;
    *) die "Unsupported target outside the home directory: $target" ;;
    esac
    path=${path%/}
    case $source in
    "$reviewed"/*) relative=${source#"$reviewed"/} ;;
    *) die "Unsupported source outside the configuration: $target" ;;
    esac
    exists "$source" || die "Missing source of $target"

    # Such a file belongs to the user once it exists, for example the Git identity.
    if [ "$(entry_setting "$source_config" "$target" create_if_missing)" = true ] && exists "$path"; then
      printf '%s\n' "$path" >>"$work/protected"
      printf 'keep\t%s\n' "$path" >>"$work/files"
      continue
    fi

    case $mode in
    symlink) classify "$path" symlink "$mise_state" "$relative" ;;
    copy | template)
      [ -f "$source" ] || die "Unsupported directory in $mode mode: $target"
      classify "$path" "$mode" "$mise_state" "$relative"
      ;;
    symlink-each)
      [ "$(entry_setting "$source_config" "$target" manifest)" = git ] ||
        die "Unsupported directory without a Git manifest: $target"
      set -- .
      excludes=$(entry_setting "$source_config" "$target" exclude)
      if [ -n "$excludes" ]; then
        printf '%s' "$excludes" | "$jq" -r '.[]' >"$work/excludes" || die "Unsupported exclude list of $target"
        while IFS= read -r pattern; do set -- "$@" ":(exclude)$pattern"; done <"$work/excludes"
      fi
      (cd "$source" && git -c core.quotePath=false ls-files -- "$@") >"$work/group" || die "Cannot list the files of $target"
      count=0
      while IFS= read -r name; do
        exists "$source/$name" || continue
        count=$((count + 1))
        classify "$path/$name" symlink "$mise_state" "${relative%/}/$name"
      done <"$work/group"
      expected=$(awk -v suffix=" into $target " '
          (at = index($0, suffix)) { rest = substr($0, at + length(suffix)); if (rest ~ /^\([0-9]+ files?\)$/) { gsub(/[^0-9]/, "", rest); print rest } }
        ' "$work/dry-run")
      [ "$count" = "$expected" ] || die "Found $count files for $target, but mise deploys ${expected:-an unknown number}. Update this command with the installer."
      ;;
    *) die "Unsupported mode $mode of $target" ;;
    esac
  done <"$work/entries"
}

# A conflict on a directory must not take a protected file away with it.
protect_files() {
  local path conflict
  while IFS= read -r path; do
    while IFS= read -r conflict; do
      case $path/ in
      "$conflict"/*) die "$(short "$conflict") holds $(short "$path"), which belongs to you. Move it out of the way yourself, then rerun." ;;
      esac
    done <"$work/conflicts"
  done <"$work/protected"
}

# Without its platform and purpose layers, a configuration would apply partly.
check_layers() {
  local layer layers="unix linux $purpose" found
  [ "$(uname -s)" != Darwin ] || layers="unix macos $purpose"
  for layer in $layers; do
    found=$(cd "$reviewed" && ls -d conf.d/*/"mise.$layer.toml" 2>/dev/null) || true
    [ -n "$found" ] || continue
    grep -q "^conf\.d/.*/mise\.$layer\.toml$" "$work/layers" || die "mise did not load the $layer configuration."
  done
}

# Collect everything about a configuration, and sum it up in review_id.
review() {
  reviewed=$1
  : >"$work/files"
  : >"$work/protected"
  inspect config ls --json >"$work/config.json" || die "mise cannot load the configuration."
  "$jq" -r --arg root "$reviewed/" '.[].path | select(startswith($root)) | ltrimstr($root)' "$work/config.json" | sort >"$work/layers"
  check_layers
  list_files
  sort -u "$work/files" -o "$work/files"
  sed -n 's/^conflict	//p' "$work/files" >"$work/conflicts"
  protect_files

  inspect bootstrap status --json >"$work/status.json" || die "mise cannot check the state of this machine."
  "$jq" -r '.packages // {} | to_entries[] | select(.value.available) | .key as $manager | .value.packages[]
    | select(.desired_state != "absent" and .state != "installed") | "\($manager):\(.package)"' "$work/status.json" >"$work/packages"
  "$jq" -r '.login_shell // {} | select(.available and .state != "set") | .shell' "$work/status.json" >"$work/login-shell"
  inspect ls --missing --json >"$work/tools.json" || die "mise cannot list the tools."
  "$jq" -r 'keys[]' "$work/tools.json" >"$work/tools"

  revision=$(git -C "$reviewed" rev-parse HEAD 2>/dev/null) || revision=unknown
  git -C "$reviewed" status --porcelain >"$work/changes" 2>/dev/null || : >"$work/changes"
  review_id=$(
    {
      echo "$revision $environments"
      git -C "$reviewed" diff HEAD 2>/dev/null || true
      cat "$work/changes" "$work/layers" "$work/files"
    } | git hash-object --stdin
  )
}

count_files() { grep -c "^$1	" "$work/files" || true; }

print_files() {
  sed -n "s/^$1	//p" "$work/files" | while IFS= read -r path; do echo "    $(short "$path")"; done
}

join_lines() { paste -sd ' ' - <"$1"; }

print_review() {
  local state old
  echo
  heading "Review: $purpose machine, $(platform)"
  echo "  Configuration: $(short "$config"), revision $(printf '%.12s' "$revision")"
  if [ -s "$work/changes" ]; then echo "  Local changes: $(wc -l <"$work/changes" | tr -d ' ') files, kept as they are"; fi
  if [ "$reviewed" != "$config" ] && [ "$destination" = checkout ]; then
    old=$(git -C "$config" rev-parse HEAD)
    if [ "$old" != "$revision" ]; then
      echo "  New commits:"
      git -C "$reviewed" --no-pager log --no-color --format='    %h %s' --max-count=20 "$old..HEAD"
    fi
  fi
  for state in create update; do
    [ "$(count_files "$state")" -gt 0 ] || continue
    echo "  Files to $state: $(count_files "$state")"
    print_files "$state"
  done
  if [ -s "$work/packages" ]; then echo "  Packages to install: $(join_lines "$work/packages")"; fi
  if [ -s "$work/tools" ]; then echo "  Tools to install: $(join_lines "$work/tools")"; fi
  if [ -s "$work/login-shell" ]; then echo "  Login shell to set: $(cat "$work/login-shell")"; fi
  if [ -s "$work/conflicts" ]; then
    echo "  CONFLICTS, existing files that would be replaced: $(count_files conflict)"
    print_files conflict
  fi
  if [ -z "$(sed '/^unchanged	/d; /^keep	/d' "$work/files")" ]; then
    echo "  All managed files are up to date."
  fi
  if [ "$upgrade" = 1 ]; then
    echo "  Upgrades: installed packages and tools, within their pins"
    if command -v pacman >/dev/null && [ "$full_upgrade" = true ]; then
      echo "    Arch does not support partial upgrades: this runs pacman -Syu for the whole system."
    fi
  fi
}

# Show the review and get consent for exactly this state. A state that was
# already approved passes, a changed one is shown again.
approve() {
  local question="Apply these changes?" note=${1:-}
  if [ "$review_id" = "$approved_id" ]; then return; fi
  if [ -n "$approved_id" ]; then echo "The configuration changed since the last check."; fi
  print_review
  if [ -s "$work/conflicts" ] && [ -z "$interactive$force" ]; then
    die "Conflicting files. Add --force-dotfiles to back them up and replace them. ${note:-Nothing was changed.}"
  fi
  check_privileges
  if [ -n "$interactive" ]; then
    if [ -s "$work/conflicts" ]; then question="Back up the conflicting files and apply these changes?"; fi
    confirm "$question" "$note" || cancelled "$note"
  fi
  approved_id=$review_id
}

# Fail before any change if mise will need root and cannot get it.
check_privileges() {
  local reason=
  if grep -qvE '^(brew|brew-cask|macos-app|mas|flatpak-user):' "$work/packages"; then reason="installing packages"; fi
  if [ -s "$work/login-shell" ]; then reason="${reason:-changing the login shell}"; fi
  if [ "$upgrade" = 1 ] && [ "$(uname -s)" != Darwin ]; then reason="${reason:-upgrading packages}"; fi
  [ -n "$reason" ] && [ "$(id -u)" -ne 0 ] || return 0
  command -v sudo >/dev/null || die "Administrator rights are needed for $reason, but sudo is missing."
  if [ -z "$interactive" ]; then
    sudo -n true 2>/dev/null || die "Administrator rights are needed for $reason. Run sudo -v first, or rerun in a terminal without --yes."
  else
    echo "  sudo may ask for your password, for $reason."
  fi
}

# --- Changes

# A new directory for the originals that this run replaces.
new_backup() {
  mkdir -p "$state/backups"
  backup=$(mktemp -d "$state/backups/$(date +%Y%m%d-%H%M%S).XXXXXX")
}

# Move the approved conflicts away, because mise replaces edited copies and
# foreign links without keeping them.
back_up_files() {
  local path destination
  [ -s "$work/conflicts" ] || return 0
  new_backup
  echo "Backing up to $(short "$backup")"
  while IFS= read -r path; do
    destination=$backup/${path#"$HOME"/}
    mkdir -p "${destination%/*}"
    log "Backup: $(short "$path") to $(short "$destination")"
    printf '%s\t%s\n' "$path" "$destination" >>"$work/moved"
    mv "$path" "$destination"
  done <"$work/conflicts"
}

# Put originals back where a failed run left nothing in their place.
# shellcheck disable=SC2329 # Called by finish.
restore_files() {
  local path destination
  [ -n "$work" ] && [ -s "$work/moved" ] || return 0
  while IFS=$'\t' read -r path destination; do
    exists "$destination" || continue
    if exists "$path"; then
      echo "The original of $(short "$path") is in $(short "$destination")" >&2
    else
      mkdir -p "${path%/*}" && mv "$destination" "$path"
      echo "Restored $(short "$path")" >&2
      log "Restored: $(short "$path")"
    fi
  done <"$work/moved"
}

# Remember which copies are still as deployed, so that an update can replace
# them without asking. Must run before the configuration changes.
find_pristine_files() {
  : >"$work/pristine"
  [ "$destination" != unrelated ] && [ "$destination" != empty ] || return 0
  fresh dotfiles status --json </dev/null 2>/dev/null |
    "$jq" -r --arg home "$HOME/" '.files[] | select(.state == "applied" and .mode != "symlink-each") | .target | sub("^~/"; $home)' \
      >"$work/pristine" 2>/dev/null || : >"$work/pristine"
}

save_purpose() {
  purpose_tool save "$purpose" || die "Cannot save the purpose."
  log "Purpose: $purpose"
}

# Apply the approved configuration. Terminal and stdin stay attached for sudo,
# Git, SSH and the questions of mise.
apply_approved() {
  local status=0
  back_up_files
  set -- bootstrap --yes
  if [ "$upgrade" = 1 ]; then
    set -- "$@" --upgrade
    export MISE_SYSTEM_PACKAGES_PACMAN_FULL_UPGRADE=$full_upgrade
  fi
  log "Applying revision $revision"
  if [ -n "$interactive" ]; then
    live "$@" --prompt-vars || status=$?
  else
    live "$@" </dev/null || status=$?
  fi
  if [ "$status" -ne 0 ]; then
    die "mise bootstrap failed. Fix the problem above, then run: $(retry_command)" "$status"
  fi
  log "Applied revision $revision"
  : >"$work/moved"
  echo
  echo "Done. This is a $purpose machine."
  if [ -n "$backup" ]; then echo "Your original files are in $(short "$backup")"; fi
  quick_checks
}

retry_command() {
  if exists "$HOME/.local/bin/dotfiles"; then echo "dotfiles apply"; else echo "bash $(short "$config")/bin/dotfiles.sh apply"; fi
}

# Run a bootstrap that only changes the checkout: one part, which belongs to the
# other operating system. The parts of this one, and tasks, could do real work.
stage() {
  local part=macos-launchd-agents
  [ "$(uname -s)" != Darwin ] || part=linux-systemd-units
  live bootstrap "$@" --only "$part" --yes
}

# Bring the checkout to the reviewed revision, without applying anything.
stage_update() {
  stage --update || die "Updating the checkout failed." "$?"
  log "Checked out revision $(git -C "$config" rev-parse HEAD)"
}

stage_adoption() {
  local moved=
  if [ "$destination" = unrelated ]; then
    moved=$config_backup
    log "Backup: $(short "$config") to $(short "$moved")"
    mv "$config" "$moved"
    echo "Moved the previous configuration to $(short "$moved")"
  fi
  if ! stage --adopt "$repository" --save-env; then
    if [ -n "$moved" ]; then
      rmdir "$config" 2>/dev/null || true
      if exists "$config"; then
        echo "The previous configuration is in $(short "$moved")" >&2
      else
        mv "$moved" "$config"
        log "Restored: $(short "$config")"
        echo "Restored $(short "$config")" >&2
      fi
    fi
    die "Adopting the repository failed."
  fi
  config_real=$(cd "$config" && pwd -P)
  log "Adopted revision $(git -C "$config" rev-parse HEAD)"
}

# The staged checkout can differ from the reviewed one if someone pushed in
# between. Nothing fetches after this point, so this is what will be applied.
approve_staged() {
  review "$config"
  approve "The checkout is updated but not applied. Continue with: $(retry_command)"
}

# --- Checks

check() {
  local result=$1 text=$2 fix=${3:-}
  case $result in
  ok) [ -n "$quiet" ] || echo "OK        $text" ;;
  failed)
    failures=$((failures + 1))
    echo "FAILED    $text"
    log "Check failed: $text"
    ;;
  optional) echo "OPTIONAL  $text" ;;
  esac
  if [ "$result" != ok ] && [ -n "$fix" ]; then echo "          $fix"; fi
}

check_mise() {
  if [ -z "$mise" ]; then
    check failed "mise is missing" "Run the installer again."
  elif version_at_least "${mise_version:-0}" "$min_mise"; then
    check ok "mise $mise_version"
  else
    check failed "mise $mise_version is older than $min_mise" "Update it with your package manager or mise self-update."
  fi
}

# Uses only what is saved, like a new shell. Fails if the rest cannot work.
check_configuration() {
  local name saved layer missing=
  if ! saved=$(purpose_tool read 2>/dev/null); then
    check failed "No single purpose is saved" "Run: dotfiles purpose personal, or dotfiles purpose work"
    return 1
  fi
  check ok "Purpose: $saved"

  if ! fresh config ls --json >"$work/fresh.json" 2>"$work/errors" </dev/null; then
    check failed "mise cannot load its configuration" "Run: mise config ls"
    return 1
  fi
  for layer in mise.toml mise.unix.toml "mise.$saved.toml"; do
    name=$(cd "$config" && ls -d conf.d/*/"$layer" 2>/dev/null) || true
    [ -n "$name" ] || continue
    grep -F "\"$config/conf.d/" "$work/fresh.json" | grep -qF "/$layer\"" || missing="$missing $layer"
  done
  if [ -n "$missing" ]; then
    check failed "New shells do not load:$missing" "Run: dotfiles purpose $saved, then dotfiles apply"
    return 1
  fi
  check ok "Platform and purpose configuration loaded"
}

check_state() {
  local list
  if ! list=$(fresh ls --missing 2>/dev/null </dev/null | awk '{ print $1 }' | paste -sd ' ' -); then
    check failed "Cannot list the tools" "Run: mise ls --missing"
  elif [ -n "$list" ]; then
    check failed "Missing tools: $list" "Run: dotfiles apply"
  else
    check ok "All tools are installed"
  fi

  if ! fresh dotfiles status --json >"$work/fresh.json" 2>/dev/null </dev/null; then
    check failed "Cannot check the managed files" "Run: mise dotfiles status"
  elif fresh dotfiles status --missing >/dev/null 2>&1 </dev/null; then
    check ok "Managed files are in place"
  else
    list=
    if [ -n "$jq" ]; then
      list=": $("$jq" -r '[.files[] | select(.state != "applied") | .target] | join(" ")' "$work/fresh.json")"
    fi
    check failed "Managed files differ$list" "Compare with mise dotfiles diff, then run: dotfiles apply"
  fi
}

check_git() {
  local key
  if [ -n "$(cd "$HOME" && git config user.name)" ] && [ -n "$(cd "$HOME" && git config user.email)" ]; then
    check ok "Git identity is set"
  else
    check optional "No Git identity" "Run dotfiles apply in a terminal, or set user.name and user.email in ~/.config/git/config.local"
  fi
  [ "$(cd "$HOME" && git config --bool commit.gpgsign)" = true ] || return 0
  key=$(cd "$HOME" && git config --type=path user.signingkey) || key=
  case $key in
  "") check optional "No Git signing key, but commits are signed by default" "Set user.signingkey in ~/.config/git/config.local" ;;
  /*)
    if [ -e "$key" ]; then
      check ok "Git signing key is set"
    else
      check failed "The Git signing key file is missing" "Set user.signingkey in ~/.config/git/config.local"
    fi
    ;;
  *) check ok "Git signing key is set" ;;
  esac
}

check_path() {
  case ":$PATH:" in
  *":$HOME/.local/bin:"*) check ok "$(short "$HOME/.local/bin") is on PATH" ;;
  *) check optional "$(short "$HOME/.local/bin") is not on PATH in this shell" "Open a new shell to use the dotfiles command." ;;
  esac
}

check_ssh() {
  local settings agent file status=0
  if ! command -v ssh >/dev/null; then
    check failed "OpenSSH client is missing" "Install it with the package manager of this system."
    return
  fi
  settings=$(ssh -G github.com 2>/dev/null) || settings=
  agent=$(printf '%s\n' "$settings" | sed -n 's/^identityagent //p')
  case $agent in
  "" | SSH_AUTH_SOCK) agent=${SSH_AUTH_SOCK:-} ;;
  "~/"*) agent=$HOME/${agent#"~/"} ;;
  esac
  if [ -n "$agent" ]; then
    SSH_AUTH_SOCK=$agent ssh-add -l >/dev/null 2>&1 || status=$?
    if [ "$status" -eq 0 ]; then
      check ok "The SSH agent holds a key"
      return
    fi
  fi
  while IFS= read -r file; do
    case $file in "~/"*) file=$HOME/${file#"~/"} ;; esac
    if [ -f "$file" ]; then
      check ok "SSH key: $(short "$file")"
      return
    fi
  done <<<"$(printf '%s\n' "$settings" | sed -n 's/^identityfile //p')"
  if [ -n "$agent" ]; then
    check failed "No SSH key in the agent" "Unlock the agent and add a key, for example in Bitwarden Desktop."
  else
    check failed "No SSH key" "Run in a terminal: dotfiles apply"
  fi
}

check_github() {
  local gh
  gh=$(fresh which gh 2>/dev/null) || gh=$(command -v gh) || {
    check failed "GitHub CLI is missing" "Run: dotfiles apply"
    return
  }
  if "$gh" auth status >/dev/null 2>&1; then
    check ok "GitHub CLI is logged in"
  else
    check optional "GitHub CLI is not logged in" "Run: gh auth login"
  fi
}

check_login_shell() {
  local shell
  [ -n "$jq" ] || return 0
  shell=$(fresh bootstrap status --json 2>/dev/null </dev/null |
    "$jq" -r '.login_shell // {} | select(.available and .state != "set") | .shell') || shell=
  if [ -n "$shell" ]; then
    check failed "The login shell is not $shell" "Run: dotfiles apply"
  else
    check ok "Login shell"
  fi
}

check_wsl() {
  local script name output
  in_wsl || return 0
  for name in ssh shell; do
    script=$config/conf.d/$name/check-wsl.sh
    [ -f "$script" ] || continue
    if output=$(sh "$script" 2>&1); then
      check ok "WSL: $name integration with Windows"
    else
      check failed "WSL: $name integration with Windows"
      printf '%s\n' "$output" | sed 's/^/          /'
    fi
  done
}

# Local checks after a change. They report, but never fail a successful run.
quick_checks() {
  quiet=1
  failures=0
  if check_configuration; then check_state; fi
  check_git
  check_path
  echo "Run dotfiles doctor to check SSH, GitHub and the rest."
}

# --- Commands

command_install() {
  [ -f "$tools/conf.d/base/purpose.sh" ] || die "Incomplete dotfiles repository."
  need_consent_source
  find_gum install
  inspect_destination
  resolve_purpose
  log_start install
  find_pristine_files

  if [ "$destination" = checkout ]; then
    echo "Found an existing checkout in $(short "$config")"
    update_checkout
    return
  fi

  if [ "$destination" = unrelated ]; then
    config_backup=$config.backup-$(date +%Y%m%d-%H%M%S)
    while exists "$config_backup"; do config_backup=${config_backup}x; done
    echo
    echo "Another mise configuration is in $(short "$config")"
    echo "It would move to $(short "$config_backup")"
    if [ -z "$backup_config" ]; then
      [ -n "$interactive" ] || die "Add --backup-config to allow this. Nothing was changed."
      confirm "Move it and use these dotfiles instead?" || cancelled
    fi
  fi
  trust_links=
  review "$tools"
  approve
  stage_adoption
  # From here on, the adopted checkout is the configuration.
  tools=$config
  save_purpose
  approve_staged
  apply_approved
}

update_checkout() {
  prepare_update
  review "$candidate"
  approve
  stage_update
  save_purpose
  approve_staged
  apply_approved
}

command_update() {
  need_checkout
  need_consent_source
  need_our_origin
  resolve_purpose
  if [ "$upgrade" = 1 ]; then log_start upgrade; else log_start update; fi
  find_pristine_files
  update_checkout
}

command_apply() {
  need_checkout
  need_consent_source
  resolve_purpose
  log_start apply
  find_pristine_files
  review "$config"
  approve
  save_purpose
  apply_approved
}

command_preview() {
  need_checkout
  resolve_purpose
  if [ -n "$jq" ]; then
    find_pristine_files
    review "$config"
    print_review
  else
    reviewed=$config
    inspect dotfiles status --verbose || die "mise cannot check the managed files."
    inspect bootstrap status || die "mise cannot check the state of this machine."
    echo
    echo "jq is not installed, so this shows the state from mise. dotfiles apply gets jq and lists every file."
  fi
  echo
  echo "Nothing was changed."
}

command_purpose() {
  local saved
  need_checkout
  if [ -z "$argument" ]; then
    purpose_tool read
    return
  fi
  saved=$(purpose_tool read 2>/dev/null) || saved=
  if [ "$saved" = "$argument" ]; then
    echo "The purpose is already $saved. Run dotfiles apply to apply it."
    return
  fi
  need_consent_source
  purpose=$argument
  select_environments
  log_start "purpose $purpose"
  find_pristine_files
  review "$config"
  print_review
  echo
  echo "Changing the purpose keeps installed applications, your Git identity and signing key."
  echo "Review these yourself: ~/.config/git/config.local, and the settings of your SSH and coding agents."
  if [ -n "$interactive" ]; then
    confirm "Save $purpose as the purpose of this machine?" || cancelled
  else
    [ ! -s "$work/conflicts" ] || [ -n "$force" ] ||
      die "Conflicting files. Add --force-dotfiles to back them up and replace them. Nothing was changed."
    check_privileges
  fi
  save_purpose
  if [ -n "$interactive" ]; then
    if ! confirm "Saved. Apply it now?" "The purpose is saved but not applied. Run dotfiles apply."; then
      echo "Saved, but not applied yet. Run: dotfiles apply"
      log "Saved without applying"
      return
    fi
    check_privileges
  fi
  apply_approved
}

command_status() {
  local status=0
  need_checkout
  heading "$(platform)"
  purpose=$(purpose_tool read 2>/dev/null) || purpose="not saved"
  echo "Purpose: $purpose"
  echo "Configuration: $(short "$config")"
  git -C "$config" --no-optional-locks status --short --branch 2>/dev/null || true
  echo
  fresh bootstrap status || status=$?
  return "$status"
}

command_doctor() {
  quiet=
  failures=0
  check_mise
  if [ ! -f "$config/conf.d/base/purpose.sh" ]; then
    check failed "$(short "$config") does not hold these dotfiles" "Run the installer: https://github.com/d1ll3x/dotfiles"
  elif [ -n "$mise" ]; then
    if [ "$destination" = checkout ]; then
      check ok "Checkout of $(repository_id "$repository")"
    else
      check failed "$(short "$config") has another origin, so dotfiles update cannot use it" "Compare with: git -C $(short "$config") remote -v"
    fi
    if check_configuration; then
      check_state
      check_login_shell
    fi
    check_github
  fi
  check_git
  check_ssh
  check_path
  check_wsl
  echo
  if [ "$failures" -gt 0 ]; then
    echo "$failures checks failed."
    return 1
  fi
  echo "No problems found."
}

command_logs() {
  if [ -f "$state/last-run.log" ]; then
    cat "$state/last-run.log"
  else
    echo "No operation has been recorded yet."
  fi
}

command_menu() {
  need_checkout
  find_gum
  purpose=$(purpose_tool read 2>/dev/null) || purpose="no saved purpose"
  heading "Dotfiles: $(platform), $purpose"
  choose "What do you want to do?" "Apply the local configuration" "Update and apply" \
    "Upgrade packages and tools" "Preview changes" "Show status" "Check for problems" \
    "Change the purpose" "Show the last summary" "Quit"
  case $choice in
  1) run_command apply ;;
  2) run_command update ;;
  3) run_command upgrade ;;
  4) run_command preview ;;
  5) run_command status ;;
  6) run_command doctor ;;
  7)
    choose "What is this machine for?" Personal Work
    if [ "$choice" = 1 ]; then argument=personal; else argument=work; fi
    run_command purpose
    ;;
  8) run_command logs ;;
  esac
}

run_command() {
  case $1 in
  logs)
    command_logs
    return
    ;;
  doctor) ;;
  *) need_mise ;;
  esac
  case $1$argument in
  install | apply | update | upgrade | purpose?*) find_jq install ;;
  *) if [ -n "$mise" ]; then find_jq; fi ;;
  esac
  inspect_destination
  case $1 in
  apply | update | upgrade | purpose | status) find_gum ;;
  esac
  case $1 in
  menu) command_menu ;;
  install) command_install ;;
  apply) command_apply ;;
  update) command_update ;;
  upgrade)
    upgrade=1
    command_update
    ;;
  preview) command_preview ;;
  status) command_status ;;
  doctor) command_doctor ;;
  purpose) command_purpose ;;
  esac
}

valid_purpose() {
  case $1 in personal | work) ;; *) usage_error "Unknown purpose: ${1:-(empty)}. Choose personal or work." ;; esac
}

set_purpose_option() {
  [ -z "$purpose_option" ] || usage_error "--purpose is given twice"
  valid_purpose "$1"
  purpose_option=$1
}

# Sets the options, and command with its optional argument.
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
    --force-dotfiles) force=1 ;;
    --backup-config) backup_config=1 ;;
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
  install) [ -f "$argument/bin/dotfiles.sh" ] || usage_error "Use the installer to install." ;;
  purpose) [ -z "$argument" ] || valid_purpose "$argument" ;;
  "" | apply | update | upgrade | preview | status | doctor | logs)
    [ -z "$argument" ] || usage_error "Unexpected argument: $argument"
    ;;
  *) usage_error "Unknown command: $command" ;;
  esac
  case $command in
  install | apply | update | upgrade | preview) ;;
  *) [ -z "$purpose_option" ] || usage_error "--purpose does not apply here. Use: dotfiles purpose $purpose_option" ;;
  esac
  [ -z "$backup_config" ] || [ "$command" = install ] || usage_error "--backup-config is an option of the installer"
}

main() {
  plain=
  yes=
  force=
  backup_config=
  purpose_option=
  log_file=
  work=
  parse_arguments "$@"

  [ -n "${HOME:-}" ] && [ -d "$HOME" ] || die "HOME is not a directory"
  config=${MISE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/mise}
  config=${config%/}
  case $config in /*) ;; *) die "The mise configuration directory must be an absolute path" ;; esac
  config_real=$(cd "$config" 2>/dev/null && pwd -P) || config_real=$config
  state=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles
  data=${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}
  repository=${DOTFILES_REPO:-d1ll3x/dotfiles}
  tools=$config
  full_upgrade=${MISE_SYSTEM_PACKAGES_PACMAN_FULL_UPGRADE:-true}
  gum=
  purpose=
  environments=
  approved_id=
  backup=
  upgrade=
  quiet=
  trust_links=1
  # The saved purpose decides, not the environment of the calling shell.
  unset MISE_ENV

  interactive=
  case ${CI:-} in
  "" | false | 0) if [ -t 0 ] && [ -t 1 ] && [ -z "$yes" ]; then interactive=1; fi ;;
  esac
  if [ -z "$interactive" ]; then
    export GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes}"
  fi

  if [ -z "$command" ]; then
    if [ -z "$interactive" ]; then
      usage
      exit 0
    fi
    command=menu
  fi
  if [ "$command" = install ]; then
    tools=$(cd "$argument" && pwd -P)
    argument=
  fi

  work=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles.XXXXXX")
  trap finish EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  work=$(cd "$work" && pwd -P)
  mkdir "$work/state" "$work/empty"
  local answers=${MISE_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/mise}/vars.toml
  if [ -f "$answers" ]; then cp "$answers" "$work/state"; fi

  find_mise
  local status=0
  run_command "$command"
}

# Bash reads this block completely before running it, because an update
# replaces this file.
{
  main "$@"
  exit
}
