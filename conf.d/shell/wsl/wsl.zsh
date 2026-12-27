# ~/.config/zsh/conf.d/wsl.zsh
# WSL: Windows host clipboard and browser integration.

path=("$ZDOTDIR/bin" $path)

# Open links (including gh browse / gh auth login) in the Windows host browser.
export BROWSER="$ZDOTDIR/bin/wsl-open"
export GH_BROWSER="$BROWSER"

alias open='wsl-open'
