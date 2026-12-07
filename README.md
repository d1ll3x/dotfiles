# 🏠 Dotfiles

My personal opinionated dotfiles collection. deployed and managed by [Mise](https://mise.jdx.dev), [Renovate](https://docs.renovatebot.com/modules/manager/mise/) and [Github Actions](https://mise.jdx.dev/continuous-integration.html).

## Requirements

This project only requires **mise** to be installed: `curl -fsSL https://mise.run | sh`

## Bootstrap

Bootstrapping my dotfiles is really easy.

> ⚠️ Bootstrapping my dotfiles will replace any present global mise config! Make sure you read and understand my dotfiles before running anything.

Run the following command to bootstrap:
`mise -E <profile> bootstrap --adopt d1ll3x/dotfiles --save-env`

Run this command to update:
`mise bootstrap --update`

### Tools

Tools are installed based on the profile you select and the operating system you are running.

**Linux:**

- bat
- btop
- zoxide
- fd
- fzf
- ripgrep
- eza
- starship
- jq
- lazygit
- neovim
- github-cli
- [herdr](https://herdr.dev/)
- worktrunk
- zsh

### Profiles

Profiles are env_sets defined in `miserc.toml`. Each set lists the environments it activates; `desktop` loads `mise/config.desktop.toml`.

- ci: set by GitHub Actions; the repo's `mise.ci.toml` holds its CI tasks
- desktop
