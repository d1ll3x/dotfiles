local function clone(repo)
  local name = repo:match("[^/]+$")
  local path = vim.fn.stdpath("data") .. "/lazy/" .. name
  if (vim.uv or vim.loop).fs_stat(path) then
    return path
  end

  local lockfile = vim.fn.readfile(vim.fn.stdpath("config") .. "/lazy-lock.json")
  local commit = vim.json.decode(table.concat(lockfile, "\n"))[name].commit
  local url = "https://github.com/" .. repo .. ".git"
  local out = vim.fn.system({ "git", "clone", "--filter=blob:none", "--no-checkout", url, path })
  if vim.v.shell_error == 0 then
    out = vim.fn.system({ "git", "-C", path, "checkout", "--quiet", commit })
  end
  if vim.v.shell_error ~= 0 then
    vim.fn.delete(path, "rf")
    vim.api.nvim_echo({
      { "Failed to clone " .. name .. ":\n", "ErrorMsg" },
      { out, "WarningMsg" },
      { "\nPress any key to exit..." },
    }, true, {})
    vim.fn.getchar()
    os.exit(1)
  end
  vim.cmd.helptags(path .. "/doc")
  return path
end

vim.opt.rtp:prepend(clone("folke/lazy.nvim"))
-- lazy.nvim drops the pins of plugins it does not know yet, and LazyVim declares most of them.
clone("LazyVim/LazyVim")

require("lazy").setup({
  spec = {
    -- add LazyVim and import its plugins
    { "LazyVim/LazyVim", import = "lazyvim.plugins" },
    -- import/override with your plugins
    { import = "plugins" },
  },
  defaults = {
    -- By default, only LazyVim plugins will be lazy-loaded. Your custom plugins will load during startup.
    -- If you know what you're doing, you can set this to `true` to have all your custom plugins lazy-loaded by default.
    lazy = false,
    -- It's recommended to leave version=false for now, since a lot the plugin that support versioning,
    -- have outdated releases, which may break your Neovim install.
    version = false, -- always use the latest git commit
    -- version = "*", -- try installing the latest stable version for plugins that support semver
  },
  install = { colorscheme = { "tokyonight", "habamax" } },
  checker = {
    enabled = true, -- check for plugin updates periodically
    notify = false, -- notify on update
  }, -- automatically check for plugin updates
  performance = {
    rtp = {
      -- disable some rtp plugins
      disabled_plugins = {
        "gzip",
        -- "matchit",
        -- "matchparen",
        -- "netrwPlugin",
        "tarPlugin",
        "tohtml",
        "tutor",
        "zipPlugin",
      },
    },
  },
})
