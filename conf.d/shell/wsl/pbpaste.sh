#!/bin/sh
# Paste the Windows host clipboard to stdout from WSL.
set -eu

if command -v win32yank.exe >/dev/null 2>&1; then
  exec win32yank.exe -o --lf
fi

PATH="$PATH:/mnt/c/Windows/System32/WindowsPowerShell/v1.0"
if command -v powershell.exe >/dev/null 2>&1; then
  # shellcheck disable=SC2016
  exec powershell.exe -NoLogo -NoProfile -NonInteractive -Command \
    '[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; $c = Get-Clipboard -Raw; if ($null -ne $c) { [Console]::Out.Write($c.Replace("`r", "")) }' \
    </dev/null
fi

echo "pbpaste: Windows clipboard host tool not found (install win32yank.exe or enable WSL Windows interop for powershell.exe)" >&2
exit 1
