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

Tools are installed based on the profile you select and the operating system you are running. Each module in `conf.d/` owns its tools and config:

- `cli`: bat, fd, fzf, jq, ripgrep, zoxide; btop and eza on Linux
- `shell`: starship; zsh with the `zsh` environment
- `ssh`: `~/.ssh/config`, using the Bitwarden SSH agent or a local key
- `git`: git, github-cli, lazygit, worktrunk
- `neovim`: neovim (LazyVim) and node
- `bitwarden`: Bitwarden desktop (Flatpak; needs `desktop`), bitwarden and bitwarden-secrets-manager CLIs
- `desktop`: Spotify; on Linux, Flatpak with the Flathub remote
- `agents`: [herdr](https://herdr.dev/) and claude

### Profiles

Profiles are env_sets defined in `miserc.toml`. Each set lists the environments it activates. An environment loads the matching `conf.d/<module>/mise.<env>.toml` files. Platform files such as `conf.d/cli/mise.linux.toml` load automatically.

- personal-arch: Arch Linux with zsh, desktop apps, git, neovim, Bitwarden, herdr and claude
