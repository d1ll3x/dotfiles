# 🏠 Dotfiles

My personal opinionated dotfiles collection. deployed and  managed by [mise](https://mise.jdx.dev), [Renovate](https://docs.renovatebot.com/modules/manager/mise/) and [Github Actions](https://mise.jdx.dev/continuous-integration.html).

## Requirements

This project only requires **mise** to be installed: `curl -fsSL https://mise.run | sh`

## Bootstrap

Bootstrapping my dotfiles is really easy.

> ⚠️ Bootstrapping my dotfiles will replace any present global mise config! Make sure you read and understand my dotfiles before running anything.

Run the following command to bootstrap:
`mise -E <profile> bootstrap --adopt d1ll3x/dotfiles --save-env`

Run this command to update:
`mise bootstrap --update`

### Modules

My dotfiles are modular. Modules are selected based on the 'profile' selected during bootstrap.

- neovim
- [herdr](https://herdr.dev/)
- git, github-cli and lazygit
- zsh
- agents

### Profiles

Profiles and the modules they include are defined in `miserc.toml`.

- personal
- work
- server
