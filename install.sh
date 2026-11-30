#!/usr/bin/env bash
set -euo pipefail

repo=https://github.com/d1ll3x/dotfiles.git
dir=$HOME/projects/github.com/d1ll3x/dotfiles

if ! command -v git >/dev/null || ! command -v curl >/dev/null; then
  if command -v pacman >/dev/null; then
    sudo pacman -Syu --needed --noconfirm git curl
  elif command -v apt-get >/dev/null; then
    sudo apt-get update && sudo apt-get install -y git curl
  elif command -v dnf >/dev/null; then
    sudo dnf install -y git curl
  else
    echo "No pacman, apt-get or dnf found: install git and curl yourself" >&2
    exit 1
  fi
fi

export PATH="$HOME/.local/bin:$PATH"
command -v mise >/dev/null || curl -fsSL https://mise.run | sh

profile=${1:-}
while [[ $profile != personal && $profile != work ]]; do
  read -rp "Profile for this machine (personal/work): " profile
done

# Reuse an existing checkout: main/ in the bare layout, and its own origin
# (mise compares origin as text, so a gh: clone fails against the https URL)
[[ -d $dir/.bare ]] && dir=$dir/main
if [[ -d $dir ]]; then
  repo=$(git -C "$dir" remote get-url origin)
fi

mise -E "$profile" bootstrap --from "$repo" --from-dir "$dir" --config-dir mise --save-env
