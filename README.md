# 🏠 Dotfiles

My personal dotfiles, managed with [mise](https://mise.jdx.dev), [Renovate](https://docs.renovatebot.com/modules/manager/mise/) and [GitHub Actions](https://mise.jdx.dev/continuous-integration.html).

## Requirements

Install [mise](https://mise.jdx.dev) **2026.12.16 or newer** for automatic distro and WSL detection. Check with `mise --version`.

```sh
curl -fsSL https://mise.run | sh
```

On Windows, also add `%LOCALAPPDATA%\mise\shims` to your `PATH`, so that Git can start `nvim` and `gh`.

## Bootstrap

> ⚠️ Bootstrap replaces your global mise configuration. Review the dotfiles first.

Run the same command on native machines and inside WSL. Choose one profile.

```sh
# Personal
mise -E workstation,personal bootstrap --adopt d1ll3x/dotfiles --save-env --prompt-vars

# Work
mise -E workstation,work bootstrap --adopt d1ll3x/dotfiles --save-env --prompt-vars
```

`--prompt-vars` asks for your Git name, email and SSH signing key. Choose `auto` for a local key or the Windows agent inside WSL. For native Bitwarden signing, paste the public key. Bootstrap replaces `~/.config/git/config` on each run. Keep machine-specific settings in `~/.config/git/config.local`, which mise creates only once. If you ran without a terminal, rerun `mise bootstrap --prompt-vars` interactively.

Run `gh auth login` once per installation, including inside WSL. Git uses this login for GitHub HTTPS remotes and `gh:` addresses.

Update with `mise bootstrap --update`. Mise remembers the profile selected with `--save-env`.

### Roles and platforms

`workstation` loads `dev-tools` and `ai-tools`. Add either `personal` or `work`, or omit both. Each module in `conf.d/` has a base `mise.toml` or files for specific roles and platforms.

Mise automatically loads platform files independently of the selected roles. Native Arch-family Linux, Windows and macOS get desktop apps. Other Linux distributions get CLI tools. WSL loads Linux and Unix settings plus `mise.wsl.toml` overrides, including on Arch where desktop installation is disabled.

On Windows, `personal` uses Bitwarden’s SSH agent. With `work`, bootstrap loads the local key into the Windows OpenSSH agent. If the service needs configuration, bootstrap sets it up when run as administrator or prints the commands to run manually.

### WSL 2

Enable systemd and Windows interoperability in the distribution. You can bootstrap WSL without installing these dotfiles on Windows. Set up one SSH agent on the host first.

- For Windows OpenSSH, start the OpenSSH Authentication Agent service and load your key with `ssh-add` in PowerShell.
- For [Bitwarden](https://bitwarden.com/help/ssh-agent/), disable the Windows OpenSSH Authentication Agent service, then enable the SSH agent in Bitwarden Desktop.

Inside WSL, [wsl2-ssh-agent](https://github.com/mame/wsl2-ssh-agent) connects SSH and Git signing to the Windows agent. No private key is generated in WSL. Open a new shell after bootstrap and run `ssh-add -L` to check which public keys are available.

With `auto`, bootstrap selects the only available agent key or asks you to choose among several. If no key is available, fix the agent and rerun `mise bootstrap`. The selection lives in `~/.config/git/config.signing`. A signing key in `config.local` takes precedence.

The clipboard uses `win32yank.exe` if available and falls back to Windows PowerShell. Use `pbcopy` and `pbpaste` for the Windows clipboard in the shell, or the `+` and `*` registers in Neovim. Browser links from `gh` open on Windows.

### Tools

Tools are installed based on the roles you select and the operating system you are running. Each module in `conf.d/` owns its tools and config:

- `cli`: bat, fd, fzf, jq, ripgrep, zoxide; btop and eza on Linux
- `shell`: starship; zsh on Linux and macOS
- `ssh`: `~/.ssh/config`, using an SSH agent or a local key
- `neovim`: Neovim (LazyVim) and Node.js LTS for plugins; after an update changes `lazy-lock.json`, run `:Lazy restore` to install the new pins
- `git`: git and lazygit, with `dev-tools`
- `gh`: github-cli, with `dev-tools`
- `worktrunk`: worktrunk, with `dev-tools`; creating a worktree also removes merged ones older than a day
- `agents`: [herdr](https://herdr.dev/) and claude, with `ai-tools`
- `desktop-apps`: Spotify on supported desktops, and Bitwarden Desktop on personal Arch and Windows machines
- `bitwarden`: bitwarden and bitwarden-secrets-manager CLIs, with `personal`
