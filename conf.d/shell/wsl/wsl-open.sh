#!/bin/sh
set -eu
case ${1-} in
http://* | https://*) ;;
*)
  echo 'Usage: wsl-open <http-or-https-url>' >&2
  exit 1
  ;;
esac

if command -v wslview >/dev/null 2>&1; then
  exec wslview "$1"
fi

PATH="$PATH:/mnt/c/Windows/System32/WindowsPowerShell/v1.0"
if ! command -v powershell.exe >/dev/null 2>&1; then
  echo 'wsl-open: enable Windows interoperability or install wslview' >&2
  exit 1
fi

# Passing the URL as data prevents PowerShell from interpreting it as code.
export WSL_OPEN_TARGET="$1" WSLENV="${WSLENV:+${WSLENV}:}WSL_OPEN_TARGET/w"
# shellcheck disable=SC2016
exec powershell.exe -NoLogo -NoProfile -NonInteractive -Command \
  'Start-Process -FilePath $env:WSL_OPEN_TARGET' </dev/null
