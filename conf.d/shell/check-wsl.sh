#!/bin/sh
# Check the Windows tools behind the clipboard and browser links in WSL.
# Changes nothing. Exits 1 with recovery steps on stderr if one is missing.
set -eu

PATH="$PATH:/mnt/c/Windows/System32/WindowsPowerShell/v1.0"
if command -v powershell.exe >/dev/null 2>&1; then exit 0; fi

status=0
if ! command -v win32yank.exe >/dev/null 2>&1; then
  echo "WARNING: for clipboard access enable Windows interoperability or install win32yank.exe" >&2
  status=1
fi
if ! command -v wslview >/dev/null 2>&1; then
  echo "WARNING: for browser links enable Windows interoperability or install wslview" >&2
  status=1
fi
exit "$status"
