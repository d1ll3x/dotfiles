#!/usr/bin/env bash
# Purpose migration tests: real mise, temporary homes and local Git only.
# Usage: migration.sh [test_name...], with the mise under test on PATH.
# The tests run by name.
# shellcheck disable=SC2329
set -euo pipefail

base=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
case $(uname -s) in
MINGW* | MSYS*) exec powershell -NoProfile -ExecutionPolicy Bypass -File "$base/tests/migration.ps1" "$@" ;;
esac

mise=$(command -v mise)
root=$(mktemp -d)
root=$(cd "$root" && pwd -P)
trap 'rm -rf "$root"' EXIT

fail() {
  echo "    $1" >&2
  exit 1
}

equal() {
  [ "$1" = "$2" ] || fail "${3:-value}: expected '$1', got '$2'"
}

# Run a command from an isolated home, without any setting of the caller.
isolated() {
  (cd "$home" && env -i HOME="$home" PATH="$home/bin:/usr/bin:/bin" LANG="${LANG:-C}" \
    GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 ${settings[@]+"${settings[@]}"} "$@")
}

purpose() {
  isolated bash "$base/purpose.sh" "$@"
}

# Expect an exit status, and no output on stdout.
rejects() {
  local expected=$1 status=0 output
  shift
  output=$("$@" 2>/dev/null) || status=$?
  equal "$expected" "$status" "exit status of $*"
  equal "" "$output" "output of $*"
}

saved() {
  mkdir -p "$config"
  printf '%s\n' "$@" >"$config/miserc.local.toml"
}

# Publish a release: old (roles), transition or final. A probe module records
# the layers that mise really loaded, and the legacy role it no longer needs.
release() {
  local name tree="$home/releases/$1"
  mkdir -p "$tree/conf.d/probe"
  for name in base unix linux macos personal work dev-tools; do
    [ "$1" = old ] || [ "$name" != dev-tools ] || continue
    # shellcheck disable=SC2016 # The hook expands it.
    printf '[bootstrap.hooks.final]\nrun = "echo %s >>$HOME/layers"\n' "$name" \
      >"$tree/conf.d/probe/mise$([ "$name" = base ] || echo ".$name").toml"
  done
  if [ "$1" = old ]; then
    cp "$base/tests/fixtures/pre-migration/"* "$tree"
  else
    cp -R "$base" "$tree/conf.d/base"
    cp "$base/../../.gitignore" "$tree"
    mkdir "$tree/bin"
    printf '#!/bin/sh\necho "cli of %s"\n' "$1" >"$tree/bin/dotfiles.sh"
    chmod +x "$tree/bin/dotfiles.sh"
    echo '#' >"$tree/bin/dotfiles.ps1"
  fi
  [ "$1" != transition ] || echo 'auto_env = true' >"$tree/miserc.toml"

  [ -d "$origin" ] || isolated git init -q --bare -b main "$origin"
  isolated git --git-dir="$origin" --work-tree="$tree" add -A "$tree"
  isolated git --git-dir="$origin" --work-tree="$tree" -c user.name=test \
    -c user.email=test@example.com commit -qm "$1"
}

# Run a real bootstrap. Its output shows only if it fails unexpectedly.
bootstrap() {
  rm -f "$home/layers"
  isolated "$@" </dev/null >"$home/output" 2>&1
}

expect_success() {
  bootstrap "$@" || {
    cat "$home/output" >&2
    fail "failed: $*"
  }
}

loaded() {
  local os=linux
  [ "$(uname)" != Darwin ] || os=macos
  equal "base unix $os $*" "$(paste -sd ' ' - <"$home/layers")" "loaded layers"
}

expect_migrated() {
  # mise keeps the space of a removed first entry.
  equal "$1" "$(sed 's/\[ /[/' "$config/miserc.local.toml")"
  equal "" "$(isolated git -C "$config" status --porcelain)" "git status"
}

adopt_old_release() {
  release old
  expect_success mise -E "$1" bootstrap --adopt "$origin" --save-env --yes
}

test_read_prints_the_saved_purpose() {
  saved 'env = ["workstation", "personal"]'
  equal personal "$(purpose read)"
  saved 'env = [' '  "custom", # comment' '  "work",' ']'
  equal work "$(purpose read)"
}

test_read_rejects_a_missing_or_ambiguous_purpose() {
  rejects 3 purpose read
  saved 'auto_env = true'
  rejects 3 purpose read
  saved 'env = ["workstation"]'
  rejects 3 purpose read
  saved 'env = ["personal", "work"]'
  rejects 4 purpose read
}

test_read_rejects_an_invalid_file() {
  saved 'env = ['
  rejects 1 purpose read
  saved 'env = "personal"'
  rejects 1 purpose read
}

test_select_keeps_unrelated_environments_without_writing() {
  equal work "$(purpose select work)"
  [ ! -e "$config" ] || fail "select wrote $config"
  saved 'env = ["ci", "workstation", "dev-tools", "ai-tools", "personal", "home-lab"]'
  equal ci,home-lab,work "$(purpose select work)"
  equal 'env = ["ci", "workstation", "dev-tools", "ai-tools", "personal", "home-lab"]' \
    "$(cat "$config/miserc.local.toml")"
}

test_usage_errors_are_rejected() {
  rejects 2 purpose
  rejects 2 purpose read work
  rejects 2 purpose select
  rejects 2 purpose select home
  rejects 2 purpose save Personal
  rejects 2 purpose save personal work
  [ ! -e "$config" ] || fail "a usage error wrote $config"
}

test_save_migrates_legacy_roles_and_keeps_other_settings() {
  saved '# This machine' 'env = [' '  "workstation",' '  "personal",' '  "ci",' '] # roles' \
    'ceiling_paths = ["/srv"]' '' '[env_sets]' 'lab = ["env = [", "personal"]'
  chmod 640 "$config/miserc.local.toml"
  purpose save personal
  equal '# This machine
env = [
  "ci", "personal",
] # roles
ceiling_paths = ["/srv"]
auto_env = true

[env_sets]
lab = ["env = [", "personal"]' "$(cat "$config/miserc.local.toml")"
  equal miserc.local.toml "$(ls -A "$config")" "files in $config"
  # shellcheck disable=SC2012
  equal -rw-r----- "$(ls -l "$config/miserc.local.toml" | cut -c1-10)" permissions
}

test_save_creates_the_file_and_repeats_without_writing() {
  purpose save work
  equal $'env = ["work"]\nauto_env = true' "$(cat "$config/miserc.local.toml")"
  touch -t 200001010000 "$config/miserc.local.toml"
  purpose save work
  equal "" "$(find "$config" -name miserc.local.toml -newermt 2001-01-01)" "rewritten files"
}

test_save_resolves_an_ambiguous_purpose() {
  saved 'auto_env = false' 'env = ["personal", "work"]'
  purpose save work
  equal $'auto_env = true\nenv = ["work"]' "$(cat "$config/miserc.local.toml")"
}

test_save_adds_a_purpose_to_a_file_without_one() {
  saved '[env_sets]' 'env = ["personal"]'
  purpose save work
  equal work "$(purpose read)"
  equal 'env = ["personal"]' "$(tail -1 "$config/miserc.local.toml")"
}

test_save_leaves_a_file_it_cannot_edit_alone() {
  saved 'env = ['
  rejects 1 purpose save work
  equal 'env = [' "$(cat "$config/miserc.local.toml")"
  saved 'env = ["{{ env.USER }}"]'
  rejects 1 purpose save work
  equal 'env = ["{{ env.USER }}"]' "$(cat "$config/miserc.local.toml")"
  equal miserc.local.toml "$(ls -A "$config")" "files in $config"
}

test_save_writes_through_a_symlink() {
  mkdir -p "$config"
  echo 'env = ["personal"]' >"$home/machine.toml"
  ln -s "$home/machine.toml" "$config/miserc.local.toml"
  purpose save work
  [ -L "$config/miserc.local.toml" ] || fail "the symlink was replaced"
  equal $'env = ["work"]\nauto_env = true' "$(cat "$home/machine.toml")"
}

test_custom_config_locations_are_used() {
  settings=(XDG_CONFIG_HOME="$home/xdg dir")
  purpose save work
  equal work "$(purpose read)"
  [ -e "$home/xdg dir/mise/miserc.local.toml" ] || fail "XDG_CONFIG_HOME was ignored"
  settings+=(MISE_CONFIG_DIR="$home/mise dir")
  rejects 3 purpose read
  purpose save personal
  [ -e "$home/mise dir/miserc.local.toml" ] || fail "MISE_CONFIG_DIR was ignored"
  [ ! -e "$config" ] || fail "the default location was used"
}

test_adoption_discovers_the_platform_and_saves_it() {
  release final
  expect_success env MISE_AUTO_ENV=1 mise -E personal bootstrap --adopt "$origin" --save-env --yes
  loaded personal
  expect_migrated $'env = ["personal"]\nauto_env = true'
  equal "cli of final" "$(isolated .local/bin/dotfiles)"
  expect_success mise bootstrap --yes
  loaded personal
  expect_migrated $'env = ["personal"]\nauto_env = true'
}

test_updates_through_the_transition_migrate_the_saved_roles() {
  adopt_old_release workstation,ci,work
  loaded dev-tools work
  release transition
  expect_success mise bootstrap --update --yes
  loaded work
  expect_migrated $'env = ["ci", "work"]\nauto_env = true'
  equal "cli of transition" "$(isolated .local/bin/dotfiles)"
  release final
  expect_success mise bootstrap --update --yes
  loaded work
  expect_success mise bootstrap --yes
  loaded work
  expect_migrated $'env = ["ci", "work"]\nauto_env = true'
  equal "cli of final" "$(isolated .local/bin/dotfiles)"
}

test_skipping_the_transition_stops_before_changes_and_recovers() {
  adopt_old_release workstation,personal
  release final
  ! bootstrap mise bootstrap --update --yes || fail "bootstrapped without platform files"
  grep -q 'dotfiles installer' "$home/output" || fail "no recovery step: $(cat "$home/output")"
  [ ! -e "$home/layers" ] && [ ! -e "$home/.local/bin/dotfiles" ] || fail "changed the machine"
  isolated bash "$config/conf.d/base/purpose.sh" save \
    "$(isolated bash "$config/conf.d/base/purpose.sh" read)"
  expect_success mise bootstrap --yes
  loaded personal
  expect_migrated $'env = ["personal"]\nauto_env = true'
}

test_skipping_the_transition_works_with_discovery_forced() {
  adopt_old_release workstation,personal
  release final
  expect_success env MISE_AUTO_ENV=1 mise bootstrap --update --yes
  loaded personal
  expect_success mise bootstrap --yes
  loaded personal
  expect_migrated $'env = ["personal"]\nauto_env = true'
}

test_a_purpose_for_one_run_is_not_saved() {
  release final
  rm "$home/bin/mise"
  expect_success env MISE_AUTO_ENV=1 "$mise" -E work bootstrap --adopt "$origin" --yes
  loaded work
  grep -q 'dotfiles purpose' "$home/output" || fail "no warning"
  [ ! -e "$config/miserc.local.toml" ] || fail "saved a purpose"
  saved 'env = ["personal"]'
  expect_success env MISE_AUTO_ENV=1 "$mise" -E work bootstrap --yes
  loaded work
  expect_migrated $'env = ["personal"]\nauto_env = true'
}

test_a_missing_purpose_is_left_to_an_explicit_choice() {
  adopt_old_release workstation
  release transition
  ! bootstrap mise bootstrap --update --yes || fail "bootstrapped without a purpose"
  equal 'env = ["workstation"]' "$(cat "$config/miserc.local.toml")"
  isolated bash "$config/conf.d/base/purpose.sh" save work
  expect_success mise bootstrap --yes
  loaded work
}

failed=0
# shellcheck disable=SC2046 # Function names have no spaces.
[ "$#" -gt 0 ] || set -- $(declare -F | sed -n 's/^declare -f \(test_\)/\1/p')
for name in "$@"; do
  home="$root/$name"
  config="$home/.config/mise"
  origin="$home/origin.git"
  settings=()
  mkdir -p "$home/bin"
  ln -s "$mise" "$home/bin/mise"
  # A condition would switch errexit off inside the test.
  set +e
  (
    set -e
    "$name"
  )
  status=$?
  set -e
  if [ "$status" -eq 0 ]; then echo "ok   $name"; else
    echo "FAIL $name"
    failed=1
  fi
done
exit "$failed"
