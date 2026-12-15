# ~/.zshenv

# XDG base dir specification
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_DATA_HOME="$HOME/.local/share"
export XDG_STATE_HOME="$HOME/.local/state"

# ZDOTDIR
export ZDOTDIR="$XDG_CONFIG_HOME/zsh"

# Editor
{% if mise_env is defined and "neovim" in mise_env %}
export EDITOR="nvim"
export VISUAL="nvim"
{% endif %}

# PATH
# Ensure path arrays do not contain duplicates.
typeset -gU path fpath
export PATH="$HOME/.local/bin:$PATH"
