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

# Existing checkout (main/ in the bare layout): link it and bootstrap without --from,
# whose origin check fails on clones made with a git URL alias such as gh:
[[ -d $dir/.bare ]] && dir=$dir/main
if [[ -d $dir ]]; then
  config=${XDG_CONFIG_HOME:-$HOME/.config}/mise
  # An empty folder is replaced; anything else stays untouched
  if [[ -d $config && ! -L $config ]]; then rmdir "$config" 2>/dev/null || true; fi
  if [[ -e $config && ! -L $config ]]; then
    echo "$config exists and is not a link: move it away and rerun" >&2
    exit 1
  fi
  ln -sfn "$dir/mise" "$config"
  mise -E "$profile" bootstrap --save-env
else
  mise -E "$profile" bootstrap --from "$repo" --from-dir "$dir" --config-dir mise --save-env
fi
