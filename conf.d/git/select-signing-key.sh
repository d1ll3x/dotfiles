#!/bin/sh
# Select the Git signing key from the Windows SSH agent, for signing in WSL.
# Usage: select-signing-key.sh <agent-socket>
set -eu

export SSH_AUTH_SOCK="$1"
selected="$HOME/.config/git/config.signing"

warn() {
  echo "WARNING: $1" >&2
  echo "  Then rerun mise bootstrap, or set user.signingkey in ~/.config/git/config.local" >&2
  exit 0
}

saved=$(git config --file "$selected" user.signingkey 2>/dev/null) || saved=
current=$(git -C "$HOME" config user.signingkey) || current=
if [ -n "$current" ] && [ "$current" != "$saved" ]; then
  exit 0
fi

# The agent is unavailable until mise installs and starts the bridge.
for _ in 1 2 3 4 5; do [ -S "$SSH_AUTH_SOCK" ] || sleep 1; done
keys=$(timeout 15 ssh-add -L 2>/dev/null) || keys=
if [ -z "$keys" ]; then
  if [ -n "$saved" ]; then exit 0; fi
  warn "no Git signing key: the Windows SSH agent offers no SSH key."
fi

if [ -n "$saved" ] && printf '%s\n' "$keys" | grep -qF -- "${saved#key::}"; then
  exit 0
fi

count=$(printf '%s\n' "$keys" | wc -l | tr -d ' ')
choice=1
if [ "$count" -gt 1 ]; then
  if [ ! -t 0 ]; then
    warn "the Windows SSH agent has $count keys: choose one for Git signing in a terminal."
  fi

  echo "SSH keys in the Windows agent:"
  printf '%s\n' "$keys" | ssh-keygen -lf - | cat -n
  while :; do
    printf 'Git signing key [1-%s]: ' "$count"
    read -r choice || warn "no Git signing key chosen."
    case $choice in
    "" | 0* | *[!0-9]*) continue ;;
    esac
    if [ "$choice" -le "$count" ]; then break; fi
  done
fi

key=$(printf '%s\n' "$keys" | sed -n "${choice}p" | cut -d ' ' -f 1,2)
mkdir -p "${selected%/*}"
printf '[user]\n  signingkey = "key::%s"\n' "$key" >"$selected"
echo "Saved the Git signing key in ~/.config/git/config.signing"
