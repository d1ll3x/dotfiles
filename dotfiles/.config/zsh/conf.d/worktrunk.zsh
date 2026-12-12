# ~/.config/zsh/conf.d/worktrunk.zsh

# wt is only installed on Linux: skip quietly where it is missing.
# WORKTRUNK_BIN points to a dev build instead.
_wt_bin=${WORKTRUNK_BIN:-${commands[wt]:A}}
[[ -x $_wt_bin ]] || {
  unset _wt_bin; return 0
}

# Cache the init script; regenerate when the wt binary is newer.
_wt_init=${XDG_CACHE_HOME:-$HOME/.cache}/zsh/worktrunk-init.zsh
if [[ ! -s $_wt_init || $_wt_bin -nt $_wt_init ]]; then
  mkdir -p ${_wt_init:h}
  $_wt_bin config shell init zsh >|$_wt_init.tmp && mv -f $_wt_init.tmp $_wt_init
fi
source $_wt_init
unset _wt_bin _wt_init

# aliases
alias wtl='wt list'
alias wts='wt switch'
alias wtr='wt remove'
alias wtc='wt switch --create'
alias wtcc='wt switch --create --execute=claude'
