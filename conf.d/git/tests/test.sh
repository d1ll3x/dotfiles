#!/usr/bin/env bash
# Git identity and signing tests: real mise and Git, temporary homes, stubbed keys.
# Usage: test.sh [test_name...], with the mise under test on PATH.
# shellcheck disable=SC2016,SC2046,SC2088,SC2329
set -euo pipefail

modules=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
mise=$(command -v mise)
root=$(mktemp -d)
root=$(cd "$root" && pwd -P)
trap 'rm -rf "$root"' EXIT

# Made-up key material: nothing here can sign or authenticate.
key_a='ssh-ed25519 AAAAFIXTUREKEYA alice@example.org'
key_b='ssh-ed25519 AAAAFIXTUREKEYB bob@example.org'

fail() {
  echo "    $1" >&2
  exit 1
}

equal() {
  [ "$1" = "$2" ] || fail "${3:-value}: expected '$1', got '$2'"
}

contains() {
  case $1 in *"$2"*) ;; *) fail "expected '$2' in: $1" ;; esac
}

lacks() {
  case $1 in *"$2"*) fail "unexpected '$2' in: $1" ;; esac
}

# Run a command from an isolated home, without any setting of the caller.
isolated() {
  (cd "$home" && env -i HOME="$home" PATH="$home/bin:/usr/bin:/bin" LANG="${LANG:-C}" \
    GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 AGENT_KEYS="$home/agent-keys" \
    MISE_ENV="${environments-}" "$@")
}

stub() {
  cat >"$home/bin/$1"
  chmod +x "$home/bin/$1"
}

# What the Windows agent offers, one key per line. Without keys, ssh-add fails.
agent() {
  printf '%s\n' "$@" >"$home/agent-keys"
}

select_key() {
  isolated sh "$modules/git/select-signing-key.sh" "$home/agent.sock" </dev/null 2>&1
}

# Deploy the modules under test as the global mise config.
adopt() {
  mkdir -p "$home/.config/mise/conf.d"
  cp -R "$modules/git" "$modules/ssh" "$home/.config/mise/conf.d/"
}

# Answer the setup questions, as TOML lines.
answer() {
  printf '%s\n' '[vars]' "$@" >"$home/.config/mise/config.local.toml"
}

apply_dotfiles() {
  isolated mise dotfiles apply --yes </dev/null >/dev/null 2>&1
}

final_hooks() {
  isolated mise bootstrap --only final-hook --yes </dev/null
}

signing_key() {
  isolated git config user.signingkey
}

test_the_only_agent_key_becomes_the_signing_key() {
  agent "$key_a"
  select_key >/dev/null
  equal 'key::ssh-ed25519 AAAAFIXTUREKEYA' "$(signing_key)"
}

test_signing_keys_are_never_printed() {
  agent "$key_a"
  output=$(select_key)
  lacks "$output" AAAAFIXTUREKEY
  agent "$key_b"
  output=$(select_key)
  lacks "$output" AAAAFIXTUREKEY
}

test_a_manual_signing_key_wins() {
  agent "$key_a"
  isolated git config --file .config/git/config.local user.signingkey '~/.ssh/manual.pub'
  select_key
  equal '~/.ssh/manual.pub' "$(signing_key)"
  [ ! -e "$home/.config/git/config.signing" ] || fail "replaced a manual signing key"
}

test_a_saved_key_is_kept_while_the_agent_offers_it() {
  agent "$key_b"
  select_key >/dev/null
  agent "$key_a" "$key_b"
  select_key
  equal 'key::ssh-ed25519 AAAAFIXTUREKEYB' "$(signing_key)"
}

test_a_saved_key_survives_an_unavailable_agent() {
  agent "$key_a"
  select_key >/dev/null
  : >"$home/agent-keys"
  select_key
  equal 'key::ssh-ed25519 AAAAFIXTUREKEYA' "$(signing_key)"
}

test_a_removed_key_is_replaced() {
  agent "$key_a"
  select_key >/dev/null
  agent "$key_b"
  select_key >/dev/null
  equal 'key::ssh-ed25519 AAAAFIXTUREKEYB' "$(signing_key)"
}

test_no_key_is_guessed_without_a_terminal() {
  agent "$key_a" "$key_b"
  contains "$(select_key)" 'choose one for Git signing in a terminal'
  [ ! -e "$home/.config/git/config.signing" ] || fail "guessed a signing key"
}

test_the_chosen_key_is_saved_after_an_invalid_choice() {
  # Only util-linux script can run a command on a terminal.
  script --version 2>/dev/null | grep -q util-linux || return 0
  agent "$key_a" "$key_b"
  cp "$modules/git/select-signing-key.sh" "$home/"
  printf '9\n2\n' | isolated script -qec 'sh select-signing-key.sh agent.sock' /dev/null >/dev/null
  equal 'key::ssh-ed25519 AAAAFIXTUREKEYB' "$(signing_key)"
}

test_an_empty_agent_is_a_warning() {
  : >"$home/agent-keys"
  contains "$(select_key)" 'offers no SSH key'
  [ ! -e "$home/.config/git/config.signing" ] || fail "saved an empty signing key"
}

test_the_hook_selects_a_key_only_with_auto() {
  environments=unix,linux,wsl,work
  adopt
  agent "$key_a"
  answer 'git_signing_key = "manual"'
  final_hooks >/dev/null 2>&1
  [ ! -e "$home/.config/git/config.signing" ] || fail "selected a key without auto"

  answer 'git_signing_key = " auto "'
  output=$(final_hooks 2>&1)
  equal 'key::ssh-ed25519 AAAAFIXTUREKEYA' "$(signing_key)"
  lacks "$output" AAAAFIXTUREKEY
}

test_git_is_configured_for_both_purposes() {
  for purpose in personal work; do
    environments=unix,linux,$purpose
    [ -d "$home/.config/mise" ] || adopt
    rm "$home/.config/git/config"
    apply_dotfiles
    equal true "$(isolated git config commit.gpgsign)" "$purpose signing"
  done
}

test_the_identity_comes_from_the_answers() {
  environments=unix,linux,work
  adopt
  answer 'git_user_name = "Alice \"Al\" O\\Neil"' 'git_user_email = "alice@example.org"'
  apply_dotfiles
  equal 'Alice "Al" O\Neil' "$(isolated git config user.name)"
  equal alice@example.org "$(isolated git config user.email)"
}

test_no_identity_is_written_without_answers() {
  environments=unix,linux,work
  adopt
  apply_dotfiles
  [ ! -e "$home/.config/git/config.local" ] || fail "wrote an empty identity"
}

test_a_purpose_change_keeps_the_identity_and_signing_key() {
  environments=unix,linux,work
  adopt
  answer 'git_user_name = "Alice"' 'git_user_email = "alice@example.org"'
  apply_dotfiles
  isolated git config --file .config/git/config.local user.email edited@example.org
  isolated git config --file .config/git/config.local user.signingkey '~/.ssh/manual.pub'
  before=$(cat "$home/.config/git/config.local")

  environments=unix,linux,personal
  answer 'git_user_name = "Bob"' 'git_user_email = "bob@example.org"'
  apply_dotfiles
  equal "$before" "$(cat "$home/.config/git/config.local")"
}

test_a_local_key_signs_only_without_an_agent() {
  adopt
  answer 'git_user_name = "Alice"' 'git_user_email = "alice@example.org"'
  mkdir "$home/.ssh"
  touch "$home/.ssh/id_ed25519"
  printf '%s\n' "$key_a" >"$home/.ssh/id_ed25519.pub"

  environments=unix,linux,wsl,work
  apply_dotfiles
  equal '' "$(signing_key || :)" "WSL signing key"

  rm "$home/.config/git/config.local"
  environments=unix,linux,work
  apply_dotfiles
  equal "$home/.ssh/id_ed25519.pub" "$(signing_key)"
}

failed=0
[ "$#" -gt 0 ] || set -- $(declare -F | sed -n 's/^declare -f \(test_\)/\1/p')
for name in "$@"; do
  home="$root/it's a home/$name"
  environments=
  mkdir -p "$home/bin" "$home/.config/git"
  ln -s "$mise" "$home/bin/mise"
  cp "$modules/git/config" "$home/.config/git/config"
  stub sleep <<<'#!/bin/sh'
  stub timeout <<<$'#!/bin/sh\nshift\nexec "$@"'
  stub ssh-keygen <<<$'#!/bin/sh\nexec cat >/dev/null'
  stub ssh-add <<<$'#!/bin/sh\n[ -s "$AGENT_KEYS" ] && cat "$AGENT_KEYS"'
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
