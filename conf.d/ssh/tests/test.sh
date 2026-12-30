#!/usr/bin/env bash
# SSH key, agent and rendered config tests: real mise, temporary homes, stubbed key commands.
# Usage: test.sh [test_name...], with the mise under test on PATH.
# shellcheck disable=SC2012,SC2016,SC2046,SC2088,SC2329
set -euo pipefail

modules=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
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

contains() {
  case $1 in *"$2"*) ;; *) fail "expected '$2' in: $1" ;; esac
}

lacks() {
  case $1 in *"$2"*) fail "unexpected '$2' in: $1" ;; esac
}

# Run a command from an isolated home, without any setting of the caller.
isolated() {
  (cd "$home" && env -i HOME="$home" PATH="$home/bin:/usr/bin:/bin" LANG="${LANG:-C}" \
    GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 AGENT_OUTPUT="$home/agent-output" \
    MISE_ENV="${environments-}" "$@")
}

stub() {
  cat >"$home/bin/$1"
  chmod +x "$home/bin/$1"
}

# What ssh-add -L prints, and its exit status.
agent() {
  printf '%s\n' "$2" >"$home/agent-output"
  stub ssh-add <<<$'#!/bin/sh\ncat "$AGENT_OUTPUT"\nexit '"$1"
}

# Deploy the modules under test as the global mise config.
adopt() {
  mkdir -p "$home/.config/mise/conf.d"
  cp -R "$modules/desktop-apps" "$modules/ssh" "$home/.config/mise/conf.d/"
}

apply_dotfiles() {
  isolated mise dotfiles apply --yes </dev/null 2>&1
}

# The value SSH uses for an option, from the rendered config. SSH expands ~ to
# the home of the account, not to $HOME.
ssh_option() {
  isolated ssh -G -F .ssh/config host.example.org 2>/dev/null |
    sed -n "s|^$1 ||p" | sed "s|^$(env -u HOME bash -c 'echo ~')/|~/|"
}

setup() {
  isolated sh "$modules/ssh/setup.sh" "$@" </dev/null 2>&1
}

test_no_key_is_generated_without_a_terminal() {
  contains "$(setup "$home/.ssh/id_ed25519")" 'rerun mise bootstrap in a terminal'
  equal drwx------ "$(ls -ld "$home/.ssh" | cut -c 1-10)"
  [ ! -e "$home/keygen" ] || fail "generated a key"
}

test_a_public_key_without_its_private_key_fails() {
  mkdir "$home/.ssh"
  touch "$home/.ssh/id_ed25519.pub"
  if output=$(setup "$home/.ssh/id_ed25519"); then fail "accepted a lone public key"; fi
  contains "$output" 'without its private key'
}

test_no_local_key_is_needed_with_an_agent() {
  equal '' "$(setup)"
  [ -d "$home/.ssh" ] || fail "~/.ssh is missing"
}

test_a_key_is_generated_in_a_terminal_only_once() {
  # Only util-linux script can run a command on a terminal.
  script --version 2>/dev/null | grep -q util-linux || return 0
  cp "$modules/ssh/setup.sh" "$home/"
  isolated script -qec 'sh setup.sh "$HOME/.ssh/my key"' /dev/null </dev/null >/dev/null
  contains "$(cat "$home/keygen")" "-f $home/.ssh/my key -C"
  rm "$home/keygen"
  touch "$home/.ssh/my key"
  isolated script -qec 'sh setup.sh "$HOME/.ssh/my key"' /dev/null </dev/null >/dev/null
  [ ! -e "$home/keygen" ] || fail "replaced an existing key"
}

test_the_hook_asks_for_a_key_only_without_an_agent() {
  adopt
  environments=unix,linux,arch,personal
  lacks "$(apply_dotfiles)" 'No terminal for a passphrase'
  environments=unix,linux,arch,work
  contains "$(apply_dotfiles)" "skipping $home/.ssh/id_ed25519;"
}

test_each_platform_and_purpose_has_its_identity() {
  adopt
  while read -r environments agent; do
    apply_dotfiles >/dev/null
    equal "$agent" "$(ssh_option identityagent)" "agent of $environments"
    if [ -n "$agent" ]; then equal no "$(ssh_option identitiesonly)"; else
      equal "$home/.ssh/id_ed25519" "$(ssh_option identityfile)" "key of $environments"
      equal yes "$(ssh_option identitiesonly)"
    fi
  done <<'EOF'
unix,linux,arch,linux-x64,personal ~/.bitwarden-ssh-agent.sock
unix,linux,arch,linux-x64,work
unix,linux,debian,linux-x64,personal
unix,linux,debian,linux-x64,work
unix,linux,arch,wsl,linux-x64,personal ~/.ssh/wsl2-ssh-agent.sock
unix,linux,debian,wsl,linux-x64,work ~/.ssh/wsl2-ssh-agent.sock
unix,macos,macos-arm64,personal
unix,macos,macos-arm64,work
windows,windows-x64,personal //./pipe/openssh-ssh-agent
windows,windows-x64,work
EOF
}

test_the_windows_hook_passes_the_key_and_purpose() {
  adopt
  # Run the Windows command here, with PowerShell replaced by its argument list.
  sed 's/^run_windows/run/' "$modules/ssh/mise.windows.toml" \
    >"$home/.config/mise/conf.d/ssh/mise.windows.toml"
  stub powershell <<<$'#!/bin/sh\nprintf "[%s]" "$@"; echo "[end]"'
  script="[-NoProfile][-ExecutionPolicy][Bypass][-File][$home/.config/mise/conf.d/ssh/setup.ps1]"
  environments=windows,windows-x64,personal
  contains "$(apply_dotfiles)" "${script}[end]"
  environments=windows,windows-x64
  contains "$(apply_dotfiles)" "${script}[-IdentityFile][$home/.ssh/id_ed25519][end]"
  environments=windows,windows-x64,work
  contains "$(apply_dotfiles)" \
    "${script}[-IdentityFile][$home/.ssh/id_ed25519][-UseOpenSshAgent][end]"
}

test_the_wsl_agent_check_passes_silently() {
  agent 0 'ssh-ed25519 AAAAFIXTUREKEYA alice@example.org'
  equal '' "$(isolated bash "$modules/ssh/check-wsl.sh" 2>&1)"
}

test_the_wsl_agent_check_explains_each_failure() {
  agent 1 'The agent has no identities.'
  if output=$(isolated bash "$modules/ssh/check-wsl.sh" 2>&1); then fail "accepted an empty agent"; fi
  contains "$output" 'has no keys'
  agent 2 ''
  if output=$(isolated bash "$modules/ssh/check-wsl.sh" 2>&1); then fail "accepted an unreachable agent"; fi
  contains "$output" 'cannot reach the Windows SSH agent'
}

test_the_wsl_host_check_explains_missing_tools() {
  # A WSL machine has the real Windows tools.
  [ ! -e /mnt/c/Windows ] || return 0
  if output=$(isolated bash "$modules/shell/check-wsl.sh" 2>&1); then fail "accepted a host without tools"; fi
  contains "$output" 'for clipboard access'
  contains "$output" 'for browser links'
  stub powershell.exe <<<'#!/bin/sh'
  equal '' "$(isolated bash "$modules/shell/check-wsl.sh" 2>&1)"
}

test_failed_wsl_checks_do_not_fail_the_bootstrap() {
  adopt
  cp -R "$modules/shell" "$home/.config/mise/conf.d/"
  agent 2 ''
  environments=unix,linux,arch,wsl,work
  output=$(isolated mise bootstrap --only final-hook --yes </dev/null 2>&1)
  contains "$output" 'cannot reach the Windows SSH agent'
  [ -e /mnt/c/Windows ] || contains "$output" 'for browser links'
}

test_wsl_bridge_respects_custom_mise_locations() {
  adopt
  environments=unix,linux,arch,wsl,work
  local custom="$home/custom shims"
  mkdir -p "$custom"
  printf '#!/bin/sh\necho "bridge:$*"\n' >"$custom/wsl2-ssh-agent"
  chmod +x "$custom/wsl2-ssh-agent"

  isolated env MISE_SHIMS_DIR="$custom" mise dotfiles apply --yes </dev/null >/dev/null 2>&1
  equal "bridge:--foreground --verbose --socket=$home/.ssh/wsl2-ssh-agent.sock" \
    "$(isolated "$home/.ssh/run-wsl2-ssh-agent")" "rendered MISE_SHIMS_DIR"

  local data_dir="$home/custom data"
  mkdir -p "$data_dir/shims"
  printf '#!/bin/sh\necho "data:$*"\n' >"$data_dir/shims/wsl2-ssh-agent"
  chmod +x "$data_dir/shims/wsl2-ssh-agent"
  isolated env MISE_DATA_DIR="$data_dir" mise dotfiles apply --yes </dev/null >/dev/null 2>&1
  equal "data:--foreground --verbose --socket=$home/.ssh/wsl2-ssh-agent.sock" \
    "$(isolated "$home/.ssh/run-wsl2-ssh-agent")" "rendered MISE_DATA_DIR"
}

failed=0
[ "$#" -gt 0 ] || set -- $(declare -F | sed -n 's/^declare -f \(test_\)/\1/p')
for name in "$@"; do
  home="$root/it's a home/$name"
  environments=
  mkdir -p "$home/bin"
  ln -s "$mise" "$home/bin/mise"
  stub sleep <<<'#!/bin/sh'
  stub timeout <<<$'#!/bin/sh\nshift\nexec "$@"'
  stub ssh-keygen <<<$'#!/bin/sh\necho "$*" >"$HOME/keygen"'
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
