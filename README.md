# 🏠 Dotfiles

My personal opinionated dotfiles collection. deployed and managed by [Mise](https://mise.jdx.dev), [Renovate](https://docs.renovatebot.com/modules/manager/mise/) and [Github Actions](https://mise.jdx.dev/continuous-integration.html).

## Requirements

This project only requires **mise** to be installed: `curl -fsSL https://mise.run | sh`

On Windows, also add `%LOCALAPPDATA%\mise\shims` to your `PATH`, so that Git can start `nvim` and `gh`.

## Bootstrap

Bootstrapping my dotfiles is really easy.

> ⚠️ Bootstrapping my dotfiles will replace any present global mise config! Make sure you read and understand my dotfiles before running anything.

Run the following command to bootstrap:
`mise -E <roles> bootstrap --adopt d1ll3x/dotfiles --save-env --prompt-vars`

For example, on a personal desktop:
`mise -E workstation,desktop,personal bootstrap --adopt d1ll3x/dotfiles --save-env --prompt-vars`

`--prompt-vars` asks once for your Git name, email and signing key (`auto` uses the local SSH key; with the Bitwarden agent, paste your public key), and writes them to `~/.config/git/config.local`. That file is yours to edit: mise never overwrites it. Keep machine settings there, because `~/.config/git/config` is replaced on every bootstrap. Without a terminal it is skipped; rerun `mise bootstrap --prompt-vars` later.

Then run `gh auth login` once: Git uses that login for GitHub over HTTPS, the default for `gh:` addresses.

Run this command to update:
`mise bootstrap --update`

### Tools

Tools are installed based on the roles you select and the operating system you are running. Each module in `conf.d/` owns its tools and config:

- `cli`: bat, fd, fzf, jq, ripgrep, zoxide; btop and eza on Linux
- `shell`: starship; zsh on Linux and macOS
- `ssh`: `~/.ssh/config`, using the Bitwarden SSH agent or a local key
- `neovim`: neovim (LazyVim) and node
- `git`: git and lazygit, with `dev-tools`
- `gh`: github-cli, with `dev-tools`
- `worktrunk`: worktrunk, with `dev-tools`; creating a worktree also removes merged ones older than an hour
- `agents`: [herdr](https://herdr.dev/) and claude, with `ai-tools`
- `desktop`: Spotify; on Linux, Flatpak with the Flathub remote, and Bitwarden desktop with `personal`
- `bitwarden`: bitwarden and bitwarden-secrets-manager CLIs, with `personal`

### Roles

Combine roles with `-E`. They do not name an operating system or distro, so the command stays the same when you switch distro. `conf.d/<module>/mise.<role>.toml` loads with its role, `conf.d/<module>/mise.toml` always loads, and platform files such as `conf.d/cli/mise.linux.toml` load automatically.

- `workstation`: `dev-tools` and `ai-tools`, a set defined in `miserc.toml`
- `desktop` or `headless`: with or without GUI apps
- `personal` or `work`: optional

| Machine          | Roles                           |
| ---------------- | ------------------------------- |
| Personal desktop | `workstation,desktop,personal`  |
| Work Windows     | `workstation,desktop,work`      |
| Work WSL         | `workstation,headless,work`     |
