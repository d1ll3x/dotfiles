# 🏠 dotfiles

My dotfiles, deployed with [mise](https://mise.jdx.dev).
Works on Arch, Debian, Fedora and WSL2.

> ⚠️ These are personal dotfiles: read `mise/` before running anything. Bootstrap installs
> packages with `sudo` and changes your login shell to zsh.

## 🚀 Setup

### 1. WSL only: share `~/.ssh` with Windows

Bootstrap links `~/.ssh` to Windows' `%USERPROFILE%\.ssh`, unless it already is a link or mount. ssh
needs Linux permissions on those files: WSL keeps them with `virtiofs = true` in `.wslconfig`.
Without virtiofs, add this to `/etc/wsl.conf`, then run `wsl.exe --shutdown` from Windows and reopen WSL:

```ini
[automount]
options = "metadata,umask=22,fmask=11"
```

### 2. Run the installer

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/d1ll3x/dotfiles/main/install.sh)
```

No curl yet? Use `wget -qO-` instead of `curl -fsSL`.

[`install.sh`](install.sh) installs git and mise, asks for a **personal** or **work** profile and runs
`mise bootstrap`. Bootstrap installs zsh and the tools, creates an SSH signing key, links the configs
(existing files are never overwritten) and asks for your git name and email.

### 3. Wrap up

1. Add `~/.ssh/id_ed25519.pub` to GitHub as both an authentication and a signing key.
2. Open a new terminal: your login shell is now zsh.

## 📦 Tool versions

Pinned tools are updated by [Renovate](https://docs.renovatebot.com/modules/manager/mise/) and locked
in `mise/mise.lock`. Minor and patch bumps merge automatically once CI passes; majors wait for review.
AI tools (`claude`, `copilot`) stay on `latest`.

## ✅ Code checks

[hk](https://hk.jdx.dev) formats, lints and scans for secrets on commit (`hk.pkl`) and runs the tests on push.
Its tools are pinned in the root `mise.toml`. Once per checkout:

```sh
mise install && hk install --mise
```

Day to day: `mise run fmt`, `mise run lint`, `mise run test`.

## 🔧 FAQ

| Task                          | Command                                                                                                                                                                             |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Add a file to an existing app | `mise dot add --group nvim ~/.config/nvim/lua/plugins/foo.lua`                                                                                                                      |
| Add a new app                 | `mkdir <repo>/foo`, add `foo = { target = "~/.config/foo" }` to `mise/conf.d/dotfiles.toml`, then `mise dot add --group foo ~/.config/foo/config`                                   |
| Add a tool for every machine  | `mise use -g --pin <tool>`                                                                                                                                                          |
| Add a profile-only tool       | add it to `mise/config.<profile>.toml`                                                                                                                                              |
| Update this machine           | `mise run update`                                                                                                                                                                   |
| See what's out of sync        | `mise dot status`                                                                                                                                                                   |
| Put an agent script on PATH   | add it to `agents/scripts/`, `chmod +x` it, then add `"~/.local/bin/<name>" = { source = "scripts/<name>" }` under `[dotfile_groups.agents.entries]` in `mise/conf.d/dotfiles.toml` |
| Remove an agent script        | delete it and change its entry to `"~/.local/bin/<name>" = { mode = "absent" }`: `mise dot apply` does not prune removed entries                                                    |
