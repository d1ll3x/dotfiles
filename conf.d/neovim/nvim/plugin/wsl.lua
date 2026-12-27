-- Share the shell's Windows clipboard providers and browser launcher.
local bin = vim.fn.expand("~/.config/zsh/bin/")
vim.g.clipboard = {
  name = "Windows clipboard",
  copy = { ["+"] = { bin .. "pbcopy" }, ["*"] = { bin .. "pbcopy" } },
  paste = { ["+"] = { bin .. "pbpaste" }, ["*"] = { bin .. "pbpaste" } },
  cache_enabled = 0,
}

local open = vim.ui.open
vim.ui.open = function(path, opts)
  if path:match("^https?://") and not (opts and opts.cmd) then
    opts = vim.tbl_extend("force", opts or {}, { cmd = { bin .. "wsl-open" } })
  end
  return open(path, opts)
end
