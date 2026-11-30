# ~/.config/zsh/conf.d/updates.zsh

# Warn when the last daily update failed (the timer runs unattended)
if (( $+commands[systemctl] )) && systemctl --user is-failed --quiet dev.mise.dotfiles-update.service 2>/dev/null; then
  print -P "%F{yellow}Daily update failed:%f journalctl --user -u dev.mise.dotfiles-update -n 50"
fi
