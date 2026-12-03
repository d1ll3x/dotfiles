vim.lsp.config("mise", {
  cmd = { "mise", "lsp" },
  filetypes = { "toml" },
  root_markers = { "mise.toml", ".mise.toml", "miserc.toml" },
})
vim.lsp.enable("mise")
