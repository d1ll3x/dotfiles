#!/usr/bin/env bash
# Installer and dotfiles command tests for Unix: real mise, Git and jq in
# disposable homes, with a local origin and stubs for everything privileged.
# Usage: unix.sh [test_name...], with the mise under test and jq on PATH.
# DOTFILES_TEST_BASH selects the shell that runs the scripts under test.
# shellcheck disable=SC2016,SC2088,SC2094 # Code for other shells, literal tildes, and watched output.
set -euo pipefail

base=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
repo=$(cd "$base/../.." && pwd)
mise=$(command -v mise)
# The version that the configuration declares for a tool.
pin() { sed -n "s/^$1 = \"\(.*\)\"/\1/p" "$repo/conf.d/cli-tools/mise.toml"; }
jq=$(MISE_NO_CONFIG=1 "$mise" where "jq@$(pin jq)" 2>/dev/null)/jq || jq=
gum=$(MISE_NO_CONFIG=1 "$mise" where "gum@$(pin gum)" 2>/dev/null) || gum=
[ -x "$jq" ] || jq=$(command -v jq)
shell=${DOTFILES_TEST_BASH:-$(command -v bash)}
root=$(mktemp -d)
root=$(cd "$root" && pwd -P)
trap 'rm -rf "$root"' EXIT
# A copy, because the installer may update the mise that it finds.
mkdir "$root/tools"
cp -L "$mise" "$root/tools/mise"
cp -L "$jq" "$root/tools/jq"

fail() {
  echo "    $1" >&2
  [ ! -s "$home/output" ] || sed 's/^/    | /' "$home/output" >&2
  exit 1
}

equal() {
  [ "$1" = "$2" ] || fail "${3:-value}: expected '$1', got '$2'"
}

contains() {
  grep -qF -- "$1" "${2:-$home/output}" || fail "missing '$1' in ${2:-the output}"
}

lacks() {
  ! grep -qF -- "$1" "${2:-$home/output}" || fail "unexpected '$1' in ${2:-the output}"
}

# Run a command from an isolated home, without any setting of the caller.
isolated() {
  (cd "$home" && env -i HOME="$home" PATH="$home/bin:/usr/bin:/bin" LANG="${LANG:-C}" TERM=xterm \
    TMPDIR="$home/tmp" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 MISE_OFFLINE="${offline-1}" \
    DOTFILES_REPO="${origin_url-file://$origin}" ${settings[@]+"${settings[@]}"} "$@")
}

# Run a command without a terminal. Keeps its output and exit status.
run() {
  status=0
  isolated "$@" </dev/null >"$home/output" 2>&1 || status=$?
}

# Run a command in a pseudo-terminal and type the given keys. A line such as
# "text=>keys" waits until the screen shows the text.
typing() {
  local lines=$1
  shift
  # Gum draws nothing on a terminal without a size.
  printf '#!/bin/sh\nstty cols 100 rows 40\nexec' >"$home/tty.sh"
  printf " '%s'" "$@" >>"$home/tty.sh"
  chmod +x "$home/tty.sh"
  : >"$home/status"
  {
    printf '%s\n' "$lines" | while IFS= read -r line; do
      case $line in
      *"=>"*)
        for ((i = 0; i < 300; i++)); do
          ! grep -qF -- "${line%%=>*}" "$home/output" || break
          sleep 0.1
        done
        sleep 0.5
        printf '%b' "${line#*=>}"
        ;;
      *) printf '%b' "$line" ;;
      esac
    done
    # The end of the input would hang up the terminal, so wait for the command.
    waited=0
    while [ ! -s "$home/status" ] && [ "$waited" -lt 600 ]; do
      sleep 0.1
      waited=$((waited + 1))
    done
  } | {
    if [ "$(uname -s)" = Darwin ]; then
      isolated script -q /dev/null "$home/tty.sh" || result=$?
    else
      isolated script -qec "$home/tty.sh" /dev/null || result=$?
    fi
    echo "${result:-0}" >"$home/status"
  } >"$home/output" 2>&1
  status=$(cat "$home/status")
}

installer() { run "$shell" "$repo/bin/install.sh" "$@"; }
dotfiles() { run "$shell" "$config/bin/dotfiles.sh" "$@"; }

succeeds() { equal 0 "$status" "exit status"; }
rejected() { [ "$status" -ne 0 ] || fail "expected a failure"; }

commit() {
  git -C "$origin" add -A
  git -C "$origin" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -qm "$1"
}

# A repository with the real commands and a small module of every file mode.
setup() {
  home=$root/$1/home
  origin=$root/$1/origin
  config=$home/.config/mise
  state=$home/.local/state/dotfiles
  settings=()
  mkdir -p "$home/bin" "$home/tmp" "$origin/conf.d/probe/group/sub"

  # Nothing here may reach the host.
  local name
  for name in pacman apt-get dnf brew chsh ssh-keygen ssh-add gh; do
    printf '#!/bin/sh\necho "%s $*" >>"%s/host-calls"\nexit 1\n' "$name" "$home" >"$home/bin/$name"
  done
  # mise probes for sudo without a password while it checks the state.
  printf '#!/bin/sh\n[ "$*" = "-n true" ] || echo "sudo $*" >>"%s/host-calls"\nexit 1\n' "$home" >"$home/bin/sudo"
  chmod +x "$home/bin/"*
  ln -s "$root/tools/mise" "$root/tools/jq" "$home/bin"
  ln -s "$shell" "$home/bin/bash"
  printf '[user]\n  name = Test\n  email = test@example.com\n' >"$home/.gitconfig"

  cp -R "$repo/bin" "$origin/bin"
  mkdir -p "$origin/conf.d/base"
  cp "$base/"mise*.toml "$base/purpose.sh" "$origin/conf.d/base"
  cp "$repo/.gitignore" "$origin"
  cat >"$origin/conf.d/probe/mise.toml" <<'T'
[dotfiles."~/.config/probe/copy"]
source = "copy"
mode = "copy"

[dotfiles."~/.config/probe/link"]
source = "link"
mode = "symlink"

[dotfiles."~/.config/probe/template"]
source = "template"
mode = "template"

[dotfiles."~/.config/probe/identity"]
source = "copy"
mode = "copy"
create_if_missing = true

[dotfiles."~/.config/probe/empty"]
source = "empty"
mode = "template"
create_if_missing = true
remove_empty = true

[dotfiles."~/.config/group/"]
source = "group/"
mode = "symlink-each"
manifest = "git"
exclude = ["skipped", "sub/skipped"]

[bootstrap.hooks.final]
run = "echo applied >>~/applied"
T
  local layer
  for layer in personal work; do
    printf '[vars]\nlayer = "%s"\n' "$layer" >"$origin/conf.d/probe/mise.$layer.toml"
  done
  cd "$origin"
  echo 'copy v1' >conf.d/probe/copy
  echo 'link v1' >conf.d/probe/link
  echo 'template for {{ vars.layer }}' >conf.d/probe/template
  : >conf.d/probe/empty
  echo one >conf.d/probe/group/one
  echo two >conf.d/probe/group/sub/two
  echo skipped >conf.d/probe/group/skipped
  echo skipped >conf.d/probe/group/sub/skipped
  git init -q -b main .
  commit 'first release'
  cd "$home"
}

# Run shell code before every call of the real mise.
wrap_mise() {
  unlink "$home/bin/mise"
  printf '#!/bin/sh\n%s\nexec "%s" "$@"\n' "$1" "$root/tools/mise" >"$home/bin/mise"
  chmod +x "$home/bin/mise"
}

release_v2() {
  cd "$origin"
  echo 'copy v2' >conf.d/probe/copy
  echo 'v2 for {{ vars.layer }}' >conf.d/probe/template
  echo three >conf.d/probe/group/three
  commit 'second release'
  cd "$home"
}

# Every file and link that belongs to the user or to the checkout.
snapshot() {
  (cd "$home" && find . \( -path ./bin -o -path ./host-calls -o -path ./.local/state -o -path ./.local/share -o -path ./.cache -o -path ./Library/Caches -o -path ./tmp \
    -o -name .git -o -name output -o -name status -o -name applied -o -name tty.sh \) -prune \
    -o \( -type f -o -type l \) -print | sort | while IFS= read -r path; do
      printf '%s %s %s\n' "$path" "$(readlink "$path" || true)" "$(git hash-object "$path")"
    done)
  [ ! -d "$config/.git" ] || git -C "$config" rev-parse HEAD
}

unchanged() {
  local difference
  difference=$(diff <(echo "$1") <(snapshot)) || fail "files changed: $difference"
}

install_personal() {
  installer --purpose personal --yes
  succeeds
}

test_fresh_install_deploys_everything_and_saves_the_purpose() {
  install_personal
  equal 'copy v1' "$(cat "$home/.config/probe/copy")"
  equal 'link v1' "$(cat "$home/.config/probe/link")"
  equal 'template for personal' "$(cat "$home/.config/probe/template")"
  equal two "$(cat "$home/.config/group/sub/two")"
  [ ! -e "$home/.config/group/skipped" ] || fail "deployed an excluded file"
  equal applied "$(cat "$home/applied")"
  run "$home/.local/bin/dotfiles" purpose
  equal personal "$(cat "$home/output")" "saved purpose"
  [ -z "$(git -C "$config" status --porcelain)" ] || fail "dirty checkout"
  [ ! -e "$home/host-calls" ] || fail "called the host: $(cat "$home/host-calls")"
}

test_second_install_changes_nothing() {
  install_personal
  local before
  before=$(snapshot)
  installer --purpose personal --yes
  succeeds
  contains "All managed files are up to date."
  unchanged "$before"
}

test_update_replaces_untouched_files_without_asking() {
  install_personal
  release_v2
  dotfiles update --yes
  succeeds
  contains "second release"
  equal 'copy v2' "$(cat "$home/.config/probe/copy")"
  equal 'v2 for personal' "$(cat "$home/.config/probe/template")"
  equal three "$(cat "$home/.config/group/three")"
  [ ! -d "$state/backups" ] || fail "backed up files that nobody edited"
}

test_update_keeps_local_changes_of_the_checkout() {
  install_personal
  release_v2
  echo local >"$config/conf.d/probe/link"
  dotfiles update --yes
  succeeds
  equal local "$(cat "$home/.config/probe/link")"
  contains "Local changes: 1 files"
}

test_update_stops_when_local_changes_collide() {
  install_personal
  release_v2
  echo local >"$config/conf.d/probe/copy"
  local before
  before=$(snapshot)
  dotfiles update --yes
  rejected
  contains "does not fit on the local changes"
  unchanged "$before"
}

# Everything a user could lose: a file, a foreign link, edited copies, a file
# in a group and a file where a directory belongs.
make_conflicts() {
  mkdir -p "$home/.config/probe" "$home/.config/group"
  echo 'my link' >"$home/.config/probe/link"
  echo 'my copy' >"$home/.config/probe/copy"
  echo 'my own' >"$home/elsewhere"
  ln -sf "$home/elsewhere" "$home/.config/probe/template"
  echo 'my identity' >"$home/.config/probe/identity"
  echo 'my one' >"$home/.config/group/one"
  echo 'my sub' >"$home/.config/group/sub"
}

test_unattended_install_refuses_conflicts() {
  make_conflicts
  local before
  before=$(snapshot)
  installer --purpose personal --yes
  rejected
  contains "~/.config/probe/link"
  contains "~/.config/probe/copy"
  contains "~/.config/probe/template"
  contains "~/.config/group/one"
  contains "~/.config/group/sub"
  contains "--force-dotfiles"
  lacks "    ~/.config/probe/identity"
  unchanged "$before"
  [ ! -e "$config" ] || fail "adopted the repository"
}

test_force_keeps_every_original_in_a_backup() {
  make_conflicts
  installer --purpose personal --yes --force-dotfiles
  succeeds
  equal 'copy v1' "$(cat "$home/.config/probe/copy")"
  equal two "$(cat "$home/.config/group/sub/two")"
  equal 'my identity' "$(cat "$home/.config/probe/identity")"
  equal 'my own' "$(cat "$home/elsewhere")"
  local backup
  backup=$(echo "$state/backups/"*)
  equal 'my link' "$(cat "$backup/.config/probe/link")"
  equal 'my copy' "$(cat "$backup/.config/probe/copy")"
  equal "$home/elsewhere" "$(readlink "$backup/.config/probe/template")"
  equal 'my one' "$(cat "$backup/.config/group/one")"
  equal 'my sub' "$(cat "$backup/.config/group/sub")"
  [ ! -e "$backup/.config/probe/identity" ] || fail "moved the Git identity"
}

test_unrelated_configuration_needs_its_own_consent() {
  mkdir -p "$config"
  echo '[tools]' >"$config/config.toml"
  local before
  before=$(snapshot)
  installer --purpose work --yes --force-dotfiles
  rejected
  contains "--backup-config"
  contains "~/.config/mise.backup-"
  unchanged "$before"

  installer --purpose work --yes --backup-config
  succeeds
  equal '[tools]' "$(cat "$config".backup-*/config.toml)"
  equal 'template for work' "$(cat "$home/.config/probe/template")"
}

test_checkout_of_another_repository_is_unrelated() {
  git clone -q "$origin" "$config"
  git -C "$config" remote set-url origin https://github.com/someone/dotfiles.git
  installer --purpose personal --yes
  rejected
  contains "--backup-config"
  dotfiles update --yes --purpose personal
  rejected
  contains "is not a checkout of"
}

test_linked_configuration_directory_moves_only_the_link() {
  mkdir -p "$home/.config" "$home/other"
  echo '[tools]' >"$home/other/config.toml"
  ln -s ../other "$config"
  installer --purpose personal --yes --backup-config
  succeeds
  equal '[tools]' "$(cat "$home/other/config.toml")"
  equal ../other "$(readlink "$config".backup-*)"
}

test_failed_adoption_restores_the_previous_configuration() {
  mkdir -p "$config"
  echo '[tools]' >"$config/config.toml"
  # mise works until it has to adopt the repository.
  wrap_mise 'case "$*" in *--adopt*) exit 7 ;; esac'
  local before
  before=$(snapshot)
  installer --purpose personal --yes --backup-config
  rejected
  unchanged "$before"
}

test_repository_addresses_are_equivalent() {
  install_personal
  local address
  for address in https://github.com/d1ll3x/dotfiles git@github.com:d1ll3x/dotfiles.git gh:d1ll3x/dotfiles \
    ssh://git@github.com/D1ll3x/dotfiles.git https://user:secret@github.com/d1ll3x/dotfiles.git/; do
    git -C "$config" remote set-url origin "$address"
    origin_url=d1ll3x/dotfiles dotfiles doctor
    contains "OK        Checkout of github.com/d1ll3x/dotfiles"
    lacks secret
  done
}

# The configuration from before the installer, with roles instead of defaults.
test_legacy_checkout_migrates_in_one_run() {
  local final
  git -C "$origin" checkout -q --orphan legacy
  git -C "$origin" read-tree --empty
  git -C "$origin" add conf.d/probe
  git -C "$origin" --work-tree="$base/tests/fixtures/pre-migration" add config.toml miserc.toml
  git -C "$origin" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -qm legacy
  # The current release follows the legacy one.
  final=$(git -C "$origin" -c user.name=t -c user.email=t@example.com \
    commit-tree 'main^{tree}' -p legacy -m current)
  git -C "$origin" symbolic-ref HEAD refs/heads/main
  git -C "$origin" reset -q --hard "$final"

  git clone -q "$origin" "$config"
  git -C "$config" reset -q --hard origin/legacy
  [ ! -e "$config/bin" ] || fail "the legacy checkout has the new commands"
  printf 'env = ["workstation", "work", "extra"]\n' >"$config/miserc.local.toml"
  installer --purpose work --yes
  succeeds
  equal "$final" "$(git -C "$config" rev-parse HEAD)" "revision"
  equal 'template for work' "$(cat "$home/.config/probe/template")"
  dotfiles purpose
  equal work "$(cat "$home/output")"
  contains extra "$config/miserc.local.toml"
  lacks workstation "$config/miserc.local.toml"
  contains 'auto_env = true' "$config/miserc.local.toml"
}

# Someone pushes while the review of the previous revision is on screen.
test_push_during_an_update_is_checked_before_it_applies() {
  install_personal
  release_v2
  wrap_mise 'case "$*" in *--update*)
    if [ ! -e "$HOME/pushed" ]; then
      touch "$HOME/pushed"
      echo late >"'"$origin"'/conf.d/probe/group/late"
      git -C "'"$origin"'" add .
      git -C "'"$origin"'" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -qm "late push"
    fi ;;
  esac'
  echo mine >"$home/.config/group/late"
  dotfiles update --yes
  rejected
  contains "changed since the last check"
  contains "~/.config/group/late"
  contains "dotfiles apply"
  equal mine "$(cat "$home/.config/group/late")"
  equal 'copy v1' "$(cat "$home/.config/probe/copy")"

  dotfiles apply --yes --force-dotfiles
  succeeds
  equal late "$(cat "$home/.config/group/late")"
}

test_failed_apply_puts_originals_back() {
  install_personal
  sed -e 's/run = .*/run = "exit 9"/' -e 's/hooks.final/hooks.pre-dotfiles/' \
    "$origin/conf.d/probe/mise.toml" >"$config/conf.d/probe/mise.toml"
  echo 'my copy' >"$home/.config/probe/copy"
  dotfiles apply --yes --force-dotfiles
  rejected
  contains "Restored ~/.config/probe/copy"
  equal 'my copy' "$(cat "$home/.config/probe/copy")"
  dotfiles logs
  contains "Result: failed"
}

test_link_into_the_configuration_is_not_written_through() {
  install_personal
  mv "$home/.config/group" "$home/group"
  ln -s mise/conf.d/probe/group "$home/.config/group"
  dotfiles apply --yes
  rejected
  contains "    ~/.config/group"
  dotfiles apply --yes --force-dotfiles
  succeeds
  [ ! -L "$home/.config/group" ] || fail "kept the link"
  equal "" "$(git -C "$config" status --porcelain)" "changes in the checkout"
}

test_linked_home_directories_stay_in_place() {
  mkdir -p "$home/disk/config" "$home/disk/local"
  ln -s disk/config "$home/.config"
  ln -s disk/local "$home/.local"
  installer --purpose personal --yes --force-dotfiles
  succeeds
  equal disk/config "$(readlink "$home/.config")"
  equal disk/local "$(readlink "$home/.local")"
  equal 'link v1' "$(cat "$home/disk/config/probe/link")"
  dotfiles apply --yes
  succeeds
  contains "All managed files are up to date."
}

test_identity_below_a_conflict_stops_the_run() {
  install_personal
  mv "$home/.config/probe" "$config/mine"
  ln -s mise/mine "$home/.config/probe"
  dotfiles apply --yes --force-dotfiles
  rejected
  contains "holds ~/.config/probe/identity, which belongs to you"
  [ -L "$home/.config/probe" ] || fail "moved the link"
}

test_purpose_change_applies_and_keeps_the_identity() {
  install_personal
  echo 'my identity' >"$home/.config/probe/identity"
  dotfiles purpose
  equal personal "$(cat "$home/output")"
  dotfiles purpose work --yes
  succeeds
  contains "Review these yourself"
  equal 'template for work' "$(cat "$home/.config/probe/template")"
  equal 'my identity' "$(cat "$home/.config/probe/identity")"
  dotfiles purpose
  equal work "$(cat "$home/output")"
}

test_preview_and_other_reads_change_nothing() {
  install_personal
  echo 'my copy' >"$home/.config/probe/copy"
  release_v2
  local before log
  before=$(snapshot)
  log=$(cat "$state/last-run.log")
  dotfiles preview
  succeeds
  contains "    ~/.config/probe/copy"
  contains "Nothing was changed."
  lacks "second release"
  dotfiles preview --purpose work
  contains "Review: work machine"
  dotfiles status
  succeeds
  dotfiles doctor
  contains "FAILED    Managed files differ: ~/.config/probe/copy"
  dotfiles purpose
  dotfiles logs
  succeeds
  equal "$log" "$(cat "$home/output")" "summary"
  unchanged "$before"
}

test_usage_errors_come_before_any_change() {
  local arguments
  installer --yes
  equal 2 "$status" "missing purpose"
  installer
  equal 2 "$status" "missing terminal and --yes"
  installer --yes --purpose personal --purpose=work
  equal 2 "$status" "two purposes"
  installer --purpose both --yes
  equal 2 "$status" "unknown purpose"
  installer --purpose
  equal 2 "$status" "missing value"
  [ ! -e "$home/.config" ] || fail "wrote to the home directory"
  install_personal
  installer --yes
  equal 2 "$status" "missing purpose for an existing checkout"
  lacks "Getting the dotfiles"
  for arguments in "apply" "apply --yes --purpose work --purpose work" "purpose work" "apply --yes --purpose play" "update extra --yes" "purpose play --yes" \
    "purpose personal work" "status --purpose work" "apply --yes --backup-config" "frobnicate" "--frobnicate"; do
    # shellcheck disable=SC2086 # Split into arguments.
    dotfiles $arguments
    equal 2 "$status" "exit status of '$arguments'"
  done
  dotfiles purpose
  equal personal "$(cat "$home/output")"
}

test_without_a_terminal_the_bare_command_prints_usage() {
  install_personal
  dotfiles
  succeeds
  contains "Usage: dotfiles"
}

test_summary_holds_no_secrets() {
  install_personal
  equal "$state/last-run.log" "$(find "$state/last-run.log" -perm 600)" "summary that only its owner can read"
  dotfiles logs
  contains "Operation: install"
  contains "Purpose: personal"
  contains "Result: completed"
  lacks "$origin"
  lacks test@example.com
}

test_terminal_asks_for_the_purpose_and_cancels_safely() {
  local before
  before=$(snapshot)
  typing '2\nn\n' "$shell" "$repo/bin/install.sh" --plain
  equal 130 "$status" "exit status"
  contains "What is this machine for?"
  contains "Review: work machine"
  contains "Nothing was changed."
  unchanged "$before"

  typing '2\ny\n' "$shell" "$repo/bin/install.sh" --plain
  succeeds
  equal 'template for work' "$(cat "$home/.config/probe/template")"
}

test_script_from_stdin_asks_on_the_terminal() {
  typing '1\ny\n' "$shell" -c 'cat "$1" | "$0" -s -- --plain' "$shell" "$repo/bin/install.sh"
  succeeds
  equal 'template for personal' "$(cat "$home/.config/probe/template")"
}

test_menu_works_offline_without_gum() {
  install_personal
  typing '4\n' "$shell" "$config/bin/dotfiles.sh"
  succeeds
  contains "What do you want to do?"
  contains "All managed files are up to date."
}

test_gum_prompts_give_the_same_result() {
  if [ -z "$gum" ]; then
    echo "skipped: gum is not installed"
    return
  fi
  install_personal
  mkdir -p "$home/.local/share/mise/installs"
  ln -s "${gum%/*}" "$home/.local/share/mise/installs/gum"
  typing 'What do you want to do?=>jjjjjj\r
What is this machine for?=>j\r
Save work as the purpose=>y
Apply it now?=>y' "$shell" "$config/bin/dotfiles.sh"
  succeeds
  equal 'template for work' "$(cat "$home/.config/probe/template")"

  typing 'Save personal as the purpose=>\003' "$shell" "$config/bin/dotfiles.sh" purpose personal
  equal 130 "$status" "exit status"
  dotfiles purpose
  equal work "$(cat "$home/output")"
}

test_interrupt_puts_originals_back() {
  install_personal
  sed -e 's/run = .*/run = "kill -INT 0; sleep 5"/' -e 's/hooks.final/hooks.pre-dotfiles/' \
    "$origin/conf.d/probe/mise.toml" >"$config/conf.d/probe/mise.toml"
  echo 'my copy' >"$home/.config/probe/copy"
  # Interrupts its process group, which only a terminal of its own confines.
  typing 'y\n' "$shell" "$config/bin/dotfiles.sh" apply --plain
  equal 130 "$status" "exit status"
  equal 'my copy' "$(cat "$home/.config/probe/copy")"
  dotfiles logs
  contains "Result: stopped before it completed"
  equal "" "$(ls "$home/tmp")" "temporary files"
}

test_declined_purpose_change_is_not_saved() {
  install_personal
  typing 'n\n' "$shell" "$config/bin/dotfiles.sh" purpose work --plain
  equal 130 "$status" "exit status"
  dotfiles purpose
  equal personal "$(cat "$home/output")"
  typing 'y\nn\n' "$shell" "$config/bin/dotfiles.sh" purpose work --plain
  succeeds
  contains "not applied yet"
  equal 'template for personal' "$(cat "$home/.config/probe/template")"
  dotfiles purpose
  equal work "$(cat "$home/output")"
}

test_custom_directories_are_respected() {
  config=$home/custom/mise
  state=$home/custom/state/dotfiles
  settings=(MISE_CONFIG_DIR="$config" XDG_STATE_HOME="$home/custom/state")
  install_personal
  equal 'link v1' "$(cat "$home/.config/probe/link")"
  [ -f "$state/last-run.log" ] || fail "no summary"
  [ ! -e "$home/.config/mise" ] || fail "used the default directory"
}

test_outdated_mise_is_not_updated_without_a_terminal_question() {
  wrap_mise 'case "$*" in --version) echo "2026.1.1 linux-x64 (2026-01-01)"; exit ;; self-update*) echo "$*" >>"$HOME/updates"; exit 1 ;; esac'
  typing 'n\n' "$shell" "$repo/bin/install.sh" --plain
  equal 130 "$status" "exit status"
  contains "mise 2026.1.1, needs"
  [ ! -e "$home/updates" ] || fail "updated without consent"
}

test_missing_privileges_stop_the_installer_before_any_change() {
  # The stub of pacman claims to own mise. sudo wants a password.
  printf '#!/bin/sh\n[ "$1" = -Qoq ] || echo "pacman $*" >>"%s/host-calls"\n' "$home" >"$home/bin/pacman"
  wrap_mise 'case "$*" in --version) echo "2026.1.1 linux-x64 (2026-01-01)"; exit ;; esac'
  if [ "$(uname -s)" = Darwin ] || [ "$(id -u)" -eq 0 ]; then
    echo "skipped: needs Linux and a normal user"
    return
  fi
  installer --purpose personal --yes
  rejected
  contains "Will use: pacman -Syu mise"
  contains "Run sudo -v first"
  [ ! -e "$home/host-calls" ] || fail "called the host: $(cat "$home/host-calls")"
  [ ! -e "$home/.config" ] || fail "wrote to the home directory"
}

test_macos_needs_homebrew_even_with_git() {
  # As root, nothing would stop the real installer of Homebrew.
  if [ "$(uname -s)" = Darwin ] || [ "$(id -u)" -eq 0 ]; then
    echo "skipped: needs Linux and a normal user"
    return
  fi
  unlink "$home/bin/brew"
  printf '#!/bin/sh\n[ "$*" = -m ] && echo arm64 || echo Darwin\n' >"$home/bin/uname"
  printf '#!/bin/sh\necho 26.1\n' >"$home/bin/sw_vers"
  printf '#!/bin/sh\nexit 0\n' >"$home/bin/xcode-select"
  chmod +x "$home/bin/uname" "$home/bin/sw_vers" "$home/bin/xcode-select"
  installer --purpose personal --yes
  rejected
  contains "Homebrew missing"
  contains "Run sudo -v first"
  [ ! -e "$home/.config" ] || fail "wrote to the home directory"
}

test_reading_commands_download_nothing_without_jq() {
  install_personal
  echo 'my copy' >"$home/.config/probe/copy"
  unlink "$home/bin/jq"
  # Hide a jq of the host, and fail on every attempt to install a tool.
  mkdir "$home/system"
  ln -s /usr/bin/* "$home/system" 2>/dev/null || true
  ln -s /bin/* "$home/system" 2>/dev/null || true
  [ ! -L "$home/system/jq" ] || unlink "$home/system/jq"
  settings=(PATH="$home/bin:$home/system")
  wrap_mise 'case "$*" in exec* | install*) echo "$*" >>"$HOME/downloads"; exit 1 ;; esac'
  dotfiles preview
  succeeds
  contains "~/.config/probe/copy"
  contains "jq is not installed"
  dotfiles status
  succeeds
  dotfiles doctor
  contains "FAILED    Managed files differ"
  contains "OK        Platform and purpose configuration loaded"
  dotfiles purpose
  equal personal "$(cat "$home/output")"
  [ ! -e "$home/downloads" ] || fail "tried to download: $(cat "$home/downloads")"
  dotfiles apply --yes --force-dotfiles
  rejected
  contains "jq is missing and cannot be downloaded"
}

test_staging_never_runs_the_bootstrap_task() {
  cd "$origin"
  printf '\n[tasks.bootstrap]\nrun = "echo ran >>~/tasks"\n' >>conf.d/probe/mise.toml
  commit 'bootstrap task'
  cd "$home"
  install_personal
  equal ran "$(cat "$home/tasks")" "task runs after adoption"
  release_v2
  dotfiles update --yes
  succeeds
  equal $'ran\nran' "$(cat "$home/tasks")" "task runs after update"
}

test_target_must_stay_inside_home() {
  install_personal
  printf '\n[dotfiles."~/../notes"]\nsource = "copy"\nmode = "copy"\n' >>"$config/conf.d/probe/mise.toml"
  dotfiles preview
  rejected
  contains 'Unsupported target'
}

test_symlinked_parent_is_a_conflict() {
  install_personal
  mkdir "$home/elsewhere"
  ln -s "$home/elsewhere" "$home/redirect"
  printf '\n[dotfiles."~/redirect/notes"]\nsource = "copy"\nmode = "copy"\n' >>"$config/conf.d/probe/mise.toml"
  dotfiles apply --yes
  rejected
  contains '~/redirect'
  [ ! -e "$home/elsewhere/notes" ] || fail "wrote through a link"
}

test_pins_match_the_configuration() {
  local tool version
  for tool in gum jq; do
    version=$(pin "$tool")
    [ -n "$version" ] || fail "$tool is not declared"
    equal "$version" "$(sed -n "s/^${tool}_version=//p" "$repo/bin/dotfiles.sh")" "$tool"
  done
  version=$(sed -n 's/^min_version = "\(.*\)"/\1/p' "$base/mise.toml")
  equal "$version" "$(sed -n 's/^min_mise=//p' "$repo/bin/install.sh")" "installer minimum"
  equal "$version" "$(sed -n 's/^min_mise=//p' "$repo/bin/dotfiles.sh")" "command minimum"
}

# errexit is off inside a condition, so run the test outside of one.
run_test() {
  local result=0
  set +e
  (
    set -e
    setup "$1"
    "$1"
  ) >"$root/$1.log" 2>&1
  result=$?
  if [ "$result" -eq 0 ]; then echo "ok   $1"; else echo "FAIL $1" && cat "$root/$1.log" && touch "$root/failed"; fi
  rm -rf "${root:?}/$1"
}

tests=("$@")
# shellcheck disable=SC2207 # Function names hold no spaces.
[ "$#" -gt 0 ] || tests=($(declare -F | sed -n 's/^declare -f \(test_.*\)/\1/p'))
# Every test has its own home, so they run side by side.
jobs=${DOTFILES_TEST_JOBS:-4}
for ((worker = 0; worker < jobs; worker++)); do
  (for ((i = worker; i < ${#tests[@]}; i += jobs)); do run_test "${tests[i]}"; done) &
done
wait
[ ! -e "$root/failed" ]
