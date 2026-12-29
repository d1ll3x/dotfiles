#!/bin/sh
# Check the bridge from WSL to the Windows SSH agent. Changes nothing.
# Usage: check-wsl.sh [<agent-socket>]
# Exits 1 with recovery steps on stderr if SSH and Git signing will not work.
set -eu

export SSH_AUTH_SOCK="${1:-$HOME/.ssh/wsl2-ssh-agent.sock}"

if ! command -v ssh-add >/dev/null; then
  echo "WARNING: ssh-add not found: install the OpenSSH client of this distro" >&2
  exit 1
fi

for _ in 1 2 3 4 5; do [ -S "$SSH_AUTH_SOCK" ] || sleep 1; done

# ssh-add returns 1 for both an empty agent and an unreachable Windows host.
if keys=$(timeout 15 ssh-add -L 2>/dev/null); then exit 0; fi

if [ "$keys" = "The agent has no identities." ]; then
  cat >&2 <<'EOF'
WARNING: the Windows SSH agent has no keys: SSH and Git signing will not work.
  OpenSSH: run ssh-add in PowerShell on Windows.
  Bitwarden: unlock the desktop app and check that it holds an SSH key.
EOF
else
  cat >&2 <<'EOF'
WARNING: cannot reach the Windows SSH agent: SSH and Git signing will not work.
  OpenSSH: in PowerShell as administrator, run
    Set-Service ssh-agent -StartupType Automatic; Start-Service ssh-agent
  Bitwarden: disable that service, then enable the SSH agent in the desktop app.
  In WSL: enable systemd in /etc/wsl.conf, and read the log of the bridge with
    journalctl --user -u dev.mise.wsl2-ssh-agent
EOF
fi
exit 1
