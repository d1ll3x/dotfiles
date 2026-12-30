# Dotfiles

Choose **Personal** or **Work** once. [mise](https://mise.jdx.dev) discovers the platform, installs tools and manages the files in your home directory. [Gum](https://github.com/charmbracelet/gum) provides the interactive menu. Review this repository before running it, including the hooks under `conf.d/`.

## Install

Start in a terminal as your normal user. You need network access and permission to install packages. The installer checks Git and mise (2026.12.16 or newer), plus Homebrew on macOS. Have your package manager available and use an interactive session for any required elevation. You can start without shell activation, Gum or a checkout.

### Linux, WSL and macOS

Use Bash and curl. Download the script before invoking it so prompts can read from the terminal.

```bash
installer=$(mktemp) &&
  curl -fsSL https://raw.githubusercontent.com/d1ll3x/dotfiles/main/bin/install.sh -o "$installer" &&
  bash "$installer"
```

For unattended setup, replace the last line with `bash "$installer" --purpose personal --yes`. Use `--plain` for text prompts without Gum.

### Windows

Use Windows PowerShell 5.1 or newer. Make sure WinGet is available. If Windows blocks symbolic links, enable Developer Mode or run with the necessary rights.

```powershell
$installer = Join-Path $env:TEMP ("dotfiles-" + [guid]::NewGuid() + ".ps1")
Invoke-WebRequest -UseBasicParsing https://raw.githubusercontent.com/d1ll3x/dotfiles/main/bin/install.ps1 -OutFile $installer -ErrorAction Stop
powershell -NoProfile -ExecutionPolicy Bypass -File $installer
```

For unattended setup, append `-Purpose Work -Yes` to the last line. Use `-Plain` for text prompts. The installer adds the command directory and mise shims to your user Path. Reopen PowerShell before using `dotfiles`. Your execution policy must allow local scripts.

### After installation

Open a new shell and run `dotfiles doctor`. Run `gh auth login` separately on each machine, including inside WSL. Git uses this login for GitHub HTTPS remotes and `gh:` addresses.

Interactive setup asks for Git name, email and SSH signing key. Choose `auto` for a local key or the Windows agent inside WSL. For Bitwarden signing, supply the public key. If you skipped the questions, run `mise bootstrap --prompt-vars` from home in a terminal after reviewing the file preview. If key generation was skipped, rerun setup interactively.

Mise manages `~/.config/git/config`. Keep your identity and signing overrides in `~/.config/git/config.local`, which is only created once. Edit that file directly to change a saved identity.

## Daily use

Run `dotfiles` for the menu or use the commands directly. The menu supports plain text and respects `NO_COLOR`. With redirected input, choose an explicit command.

| Command | What it does |
| --- | --- |
| `dotfiles preview` | Inspect local changes without fetching or saving answers |
| `dotfiles apply` | Check conflicts and apply the local configuration |
| `dotfiles update` | Preview the incoming revision, update and apply |
| `dotfiles upgrade` | Update and upgrade eligible packages and tools within the pins |
| `dotfiles status` | Show provisioning and file state |
| `dotfiles doctor` | Diagnose setup and show manual recovery steps |
| `dotfiles purpose` | Print the saved purpose |
| `dotfiles purpose work` | Preview and save Work, then choose whether to apply it |
| `dotfiles logs` | Read the last operation summary |
| `dotfiles --help` | List commands and automation options |

Use `dotfiles purpose personal` to switch back. Changing purpose leaves installed apps and manual Git overrides in place. Review your SSH agent and signing key. Run `dotfiles apply` if you deferred the changes.

## Updating an older installation

**Run the installer once** if you installed before the `dotfiles` command was available or see “Platform configuration missing” after a native update. A machine that skipped the transition can lose platform discovery when mise reloads the checkout. The installer enables it for that first run, recognises the existing checkout and keeps unrelated local settings and environments. Choose a purpose if the previous selection was missing or ambiguous.

The global checkout normally lives at `~/.config/mise`. Keep custom `MISE_CONFIG_DIR` or XDG overrides in the environment of every shell that uses mise. Machine settings live in the ignored `miserc.local.toml` there. The repository supplies the modules and global locks directly.

### Backups and recovery

Review the original and backup paths before accepting a move. An unrelated mise configuration needs separate permission (`--backup-config` or `-BackupConfig`). To approve replacement of conflicting managed files unattended, use `--force-dotfiles` or `-ForceDotfiles` only after reviewing the targets. Keep local checkout changes safe by committing or stashing them before updating.

If setup stops, run `dotfiles logs` or read `$XDG_STATE_HOME/dotfiles/last-run.log` (normally `~/.local/state/dotfiles/last-run.log`) or `%LOCALAPPDATA%\dotfiles\last-run.log`. Save the summary before retrying. To restore a file, move the new file or link aside and move the saved original back to the path shown. To undo a configuration move, first move the new checkout aside, then rename the backup to the original configuration path. Review any package or service changes separately.

### Advanced native adoption

For an empty global config directory and a home without conflicting files, you can use [native adoption](https://mise.jdx.dev/bootstrap/from-repository.html) directly. These commands bypass the installer's prerequisite and backup checks. Run from home and select exactly one purpose.

```bash
cd "$HOME"
MISE_AUTO_ENV=1 mise -E personal bootstrap --adopt d1ll3x/dotfiles --save-env --prompt-vars
```

```powershell
Set-Location $HOME
$env:MISE_AUTO_ENV = '1'
mise -E work bootstrap --adopt d1ll3x/dotfiles --save-env --prompt-vars
```

The first run persists platform discovery and the purpose for later shells. Use `mise config ls`, `mise dotfiles status`, `mise bootstrap` and `mise bootstrap --update` from home. Prefer `dotfiles update` for an incoming file preview and backup checks.

## Platforms and tools

The defaults include Git, lazygit, GitHub CLI, Worktrunk, Claude Code, Herdr, Neovim, Node.js, Starship, Gum, bat, fd, fzf, jq, ripgrep and zoxide. Unix adds Zsh. Linux adds btop and eza. Worktrunk can remove merged worktrees older than a day when creating a worktree.

Personal adds the Bitwarden and Secrets Manager CLIs. Arch and Windows desktops also get Bitwarden Desktop on Personal. Spotify is installed on Arch, macOS and Windows desktops for either purpose. WSL skips desktop packages, including on Arch.

On Windows, Personal uses the Bitwarden SSH agent. Work uses a local key and the Windows OpenSSH agent. If the service needs administrator rights, follow the printed PowerShell instructions.

### WSL 2

Enable systemd and Windows interoperability. You can use WSL without installing these dotfiles on Windows. Set up one SSH agent on the host first.

- For Windows OpenSSH, start the OpenSSH Authentication Agent service and load your key with `ssh-add` in PowerShell.
- For Bitwarden, disable that service and enable the SSH agent in Bitwarden Desktop.

Inside WSL, [wsl2-ssh-agent](https://github.com/mame/wsl2-ssh-agent) connects SSH and Git signing to the host. No private key is generated in WSL. Open a new shell and run `ssh-add -L` to check the available public keys.

With `auto`, bootstrap selects the only available agent key or asks you to choose among several. If no key is available, fix the agent and rerun `dotfiles apply`. The selection lives in `~/.config/git/config.signing`. A key in `config.local` takes precedence.

The clipboard uses `win32yank.exe` if available and falls back to Windows PowerShell. Use `pbcopy` and `pbpaste` in the shell or the `+` and `*` registers in Neovim. Browser links from `gh` open on Windows.

## Contributing

In a separate development checkout, run `mise install --locked` to install the tools from `.config/mise.toml` and register hk hooks. Run `mise run lint` before committing. From home with the global checkout installed, use `mise run test` or run `test:base`, `test:git` and `test:ssh` individually. The tests require Python 3.11 or newer and use temporary homes and local Git repositories.

Regenerate machine locks with `mise lock --global` from an isolated home for each affected environment. Inspect the shared, Linux, WSL and Personal lockfiles. Regenerate the contributor lock separately with `mise lock` in the development checkout.
