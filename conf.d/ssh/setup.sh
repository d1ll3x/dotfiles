#!/bin/sh
# Create ~/.ssh, and a local key unless an agent holds the keys.
# Usage: setup.sh [<identity-file>]
set -eu

install -d -m 700 "$HOME/.ssh"

key=${1-}
if [ -z "$key" ] || [ -e "$key" ] || [ -L "$key" ]; then
  exit 0
fi

if [ -e "$key.pub" ] || [ -L "$key.pub" ]; then
  echo "Public key exists without its private key" >&2
  exit 1
fi

if [ ! -t 0 ]; then
  echo "No terminal for a passphrase: skipping $key; rerun mise bootstrap in a terminal" >&2
  exit 0
fi

ssh-keygen -t ed25519 -f "$key" -C "$(id -un)@$(uname -n)"
