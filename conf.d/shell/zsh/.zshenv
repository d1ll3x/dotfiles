# ~/.zshenv

# XDG base dir specification
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"

# The managed startup files always deploy here.
export ZDOTDIR="$HOME/.config/zsh"

# Editor
export EDITOR="nvim"
export VISUAL="nvim"

{% if vars.ssh_identity_agent -%}
# SSH agent: ssh finds it through ~/.ssh/config, but git signing needs this.
export SSH_AUTH_SOCK={{ vars.ssh_identity_agent }}
{%- endif %}

# PATH
# Ensure path arrays do not contain duplicates.
typeset -gU path fpath
export PATH="$HOME/.local/bin:$PATH"
