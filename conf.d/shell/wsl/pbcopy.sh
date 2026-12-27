#!/bin/sh
# Copy UTF-8 input to the Windows clipboard.
set -eu
if command -v win32yank.exe >/dev/null 2>&1; then
  exec win32yank.exe -i --crlf
fi

PATH="$PATH:/mnt/c/Windows/System32/WindowsPowerShell/v1.0"
if command -v powershell.exe >/dev/null 2>&1; then
  # shellcheck disable=SC2016
  exec powershell.exe -NoLogo -NoProfile -NonInteractive -Command \
    '[Console]::InputEncoding = [System.Text.Encoding]::UTF8; Set-Clipboard -Value ([Console]::In.ReadToEnd())'
fi

echo 'pbcopy: enable Windows interoperability or install win32yank.exe' >&2
exit 1
