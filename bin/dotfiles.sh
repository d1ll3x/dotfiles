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
  preview                  Show what apply would change, without changing anything
  status                   Show the state of this machine and its managed files
  purpose                  Print the saved purpose of this machine
  purpose personal|work    Save a new purpose for this machine
  logs                     Show the summary of the last operation

Options:
  --purpose personal|work  Use this purpose instead of asking
  --yes                    Run without asking; fails if a conflict needs a decision
  --plain                  Use plain prompts instead of Gum
  -h, --help               Show this help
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

# Run mise as a new shell would, with only what is saved on this machine.
fresh() {
  (cd "$HOME" && exec env -u MISE_AUTO_ENV "$mise" "$@")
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

# Remember which copies are still as deployed, so that an update can replace
# them without asking. Must run before the configuration changes.
find_pristine_files() {
  : >"$work/pristine"
  [ "$destination" != unrelated ] && [ "$destination" != empty ] || return 0
  fresh dotfiles status --json </dev/null 2>/dev/null |
    "$jq" -r --arg home "$HOME/" '.files[] | select(.state == "applied" and .mode != "symlink-each") | .target | sub("^~/"; $home)' \
      >"$work/pristine" 2>/dev/null || : >"$work/pristine"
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
  need_checkout
  if [ -z "$argument" ]; then
    resolve_purpose
    echo "$purpose"
    return
  fi
  need_consent_source
  if confirm "Change purpose to $argument?"; then
    log_start "purpose"
    purpose=$argument
    select_environments
    purpose_tool save "$purpose"
    log "Purpose: $purpose"
  fi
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
  "" | preview | status | logs) [ -z "$argument" ] || usage_error "Unexpected argument: $argument" ;;
  *) usage_error "Unknown command: $command" ;;
  esac
  case $command in
  preview) ;;
  *) [ -z "$purpose_option" ] || usage_error "--purpose does not apply here. Use: dotfiles purpose $purpose_option" ;;
  esac
}

main() {
  plain=
  yes=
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
  upgrade=
  trust_links=1
  unset MISE_ENV
  interactive=
  case ${CI:-} in
  "" | false | 0) if [ -t 0 ] && [ -t 1 ] && [ -z "$yes" ]; then interactive=1; fi ;;
  esac
  if [ -z "$command" ]; then
    usage
    exit 0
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
  case $command in
  logs) command_logs ;;
  preview)
    need_mise
    find_jq
    inspect_destination
    command_preview
    ;;
  status)
    need_mise
    find_jq
    inspect_destination
    find_gum
    command_status
    ;;
  purpose)
    need_mise
    find_jq
    inspect_destination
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
