#!/usr/bin/env bash
# The saved machine purpose, in the global miserc.local.toml.
#
#   purpose.sh read              print the saved purpose
#   purpose.sh select <purpose>  print the environments to pass to mise -E
#   purpose.sh save <purpose>    save them, with platform discovery enabled
#
# Exits 2 on usage errors, 3 without a saved purpose, 4 if both are saved and
# 1 on any other failure. Never prompts. Keep in step with purpose.ps1.
set -euo pipefail

die() {
  echo "purpose: $2" >&2
  exit "$1"
}

usage() {
  die 2 "usage: purpose.sh read | select personal|work | save personal|work"
}

# No config: it can select both purposes, which fails every other command.
mise_file() {
  env -u MISE_ENV MISE_NO_CONFIG=1 MISE_QUIET=1 mise config "$@"
}

# Print the saved environments, one per line.
environments() {
  local list
  [ -e "$1" ] || return 0
  mise_file get --file "$1" >/dev/null || die 1 "cannot read $1"
  list=$(mise_file get --file "$1" env 2>/dev/null) || return 0
  [[ $list == "["*"]" ]] || die 1 "env is not a list in $1"
  list=${list#"["}
  list=${list%"]"}
  [ -n "$list" ] || return 0
  printf '%s\n' "$list" | tr ',' '\n' | sed 's/^ *"\(.*\)"$/\1/' | while IFS= read -r name; do
    [[ $name =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die 1 "unsupported environment $name in $1"
    printf '%s\n' "$name"
  done
}

read_purpose() {
  local saved
  saved=$(environments "$1") || return 1
  saved=$(grep -xE 'personal|work' <<<"$saved" | sort -u) || true
  case $saved in
  personal | work) echo "$saved" ;;
  "") die 3 "no saved purpose in $1" ;;
  *) die 4 "both personal and work are saved in $1" ;;
  esac
}

# Legacy roles are part of the platform defaults now.
select_environments() {
  local kept
  kept=$(environments "$1")
  kept=$(printf '%s\n' "$kept" | grep -vxE 'personal|work|workstation|dev-tools|ai-tools' | grep .) || true
  printf '%s\n' ${kept:+"$kept"} "$2" | paste -sd , -
}

# mise only edits files that are valid as mise.toml, where env must be a table.
# Edit a copy in which the top-level env has another name.
rename_key() {
  awk -v from="$1" -v to="$2" '
    /^[ \t]*\[/ { tables = 1 }
    !tables && !renamed && $0 ~ "^[ \t]*[\"\047]?" from "[\"\047]?[ \t]*=" {
      sub("[\"\047]?" from "[\"\047]?", to)
      renamed = 1
    }
    { print }
  ' "$copy" >"$work/renamed"
  cat "$work/renamed" >"$copy"
}

edit() {
  MISE_TRUSTED_CONFIG_PATHS=$work mise_file set --file "$copy" "$@"
}

save_purpose() {
  local file=$1 expected name
  expected=$(select_environments "$file" "$2")
  if [ "$(environments "$file" | paste -sd , -)" = "$expected" ] &&
    [ "$(mise_file get --file "$file" auto_env 2>/dev/null)" = true ]; then
    return
  fi

  if [ -L "$file" ]; then file=$(readlink -f "$file"); fi
  mkdir -p "${file%/*}"
  # Same filesystem, so that the final rename is atomic.
  work=$(mktemp -d "${file%/*}/.purpose.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  copy=$work/miserc.local.toml
  if [ -e "$file" ]; then cp -p "$file" "$copy"; else : >"$copy"; fi

  rename_key env dotfiles_env
  for name in workstation dev-tools ai-tools personal work; do
    edit --remove dotfiles_env "$name"
  done
  edit --append dotfiles_env "$2"
  edit --type bool auto_env true
  rename_key dotfiles_env env

  [ "$(environments "$copy" | paste -sd , -)" = "$expected" ] || die 1 "cannot edit env in $file"
  mv -f "$copy" "$file"
}

config_dir=${MISE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/mise}
file=$config_dir/miserc.local.toml

case "$#:${1-}" in
1:read) read_purpose "$file" ;;
1:migrate)
  status=0
  purpose=$(read_purpose "$file") || status=$?
  case $status in
  0) save_purpose "$file" "$purpose" ;;
  3 | 4) echo "WARNING: Save a purpose with dotfiles purpose personal or work." >&2 ;;
  *) exit "$status" ;;
  esac
  ;;
2:select | 2:save)
  case $2 in
  personal | work) ;;
  *) usage ;;
  esac
  if [ "$1" = save ]; then save_purpose "$file" "$2"; else select_environments "$file" "$2"; fi
  ;;
*) usage ;;
esac
