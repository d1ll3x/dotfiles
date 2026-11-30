#!/usr/bin/env bash
# pre-dotfiles hook: get ~/.ssh ready before mise renders allowed_signers.
#  - WSL: ~/.ssh becomes a link to Windows' %USERPROFILE%\.ssh, so keys and config are shared.
#    An existing link or mount (e.g. from /etc/fstab) is kept as is.
#  - Everywhere: create a signing key once if there is none.
# Safe to re-run.
set -euo pipefail

key=$HOME/.ssh/id_ed25519

is_wsl() { [[ -n ${WSL_DISTRO_NAME:-} ]] || grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; }

if is_wsl; then
  if [[ ! -L $HOME/.ssh ]] && ! mountpoint -q "$HOME/.ssh"; then
    # Calling cmd.exe through /init (WSL's interop loader) also works when /mnt/c shows .exe
    # files without the exec bit, as it does with virtiofs.
    win_home=$(cd /mnt/c && /init /mnt/c/Windows/System32/cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r') || true
    if [[ -z $win_home ]]; then
      echo "Could not read %USERPROFILE% from Windows: check that WSL interop is enabled." >&2
      exit 1
    fi
    win_ssh=$(wslpath "$win_home")/.ssh

    if [[ -d $HOME/.ssh && -n $(ls -A "$HOME/.ssh") ]]; then
      echo "$HOME/.ssh already has files. Move them to $win_ssh, remove it, then re-run." >&2
      exit 1
    fi
    rmdir "$HOME/.ssh" 2>/dev/null || true
    mkdir -p "$win_ssh"
    ln -s "$win_ssh" "$HOME/.ssh"
    echo "Linked ~/.ssh -> $win_ssh"
  fi

  # OpenSSH rejects private keys that others can read. Tighten them where Windows files keep
  # Linux permissions (virtiofs, or 9p with the "metadata" mount option), then verify.
  chmod 700 "$HOME/.ssh/" 2>/dev/null || true
  private=(find -L "$HOME/.ssh" -maxdepth 1 -type f ! -name '*.pub' -perm /077)
  "${private[@]}" -exec chmod go= {} + 2>/dev/null || true
  open=$("${private[@]}")
  if [[ -n $open ]]; then
    cat >&2 <<EOF
ssh rejects these files because others can read them:
$open
/mnt/c needs to keep Linux permissions: use virtiofs, or add to /etc/wsl.conf:

  [automount]
  options = "metadata,umask=22,fmask=11"

Then run \`wsl.exe --shutdown\` from Windows, reopen WSL and re-run \`mise bootstrap\`.
EOF
    exit 1
  fi
else
  install -d -m 700 "$HOME/.ssh"
fi

if [[ ! -f $key ]]; then
  echo "Creating a key to sign commits on this machine; choose a passphrase:"
  ssh-keygen -t ed25519 -f "$key" -C "$USER@$(uname -n)"
  printf '\nAdd this key to GitHub (auth + signing):\n  %s\n\n' "$(cat "$key.pub")"
fi
