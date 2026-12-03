# ~/.config/zsh/.zshrc

# GPG
export GPG_TTY=$(tty)

# Mise shell activation
eval "$(mise activate zsh)"

# Zstyle plugin customizations
source $ZDOTDIR/.zstyles

# Antidote zsh plugin manager
source $ZDOTDIR/antidote-fast.zsh

# Zoxide
eval "$(zoxide init zsh)"

# Fzf
eval "$(fzf --zsh)"
