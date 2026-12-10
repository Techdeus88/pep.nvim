-- The user command only. Everything behind it is required on first use.
if vim.g.loaded_pep then
  return
end
vim.g.loaded_pep = true

-- pep waits on everything with vim.async; without it nothing in pep can run.
if vim.async == nil or vim.pack == nil then
  vim.notify('pep.nvim needs a Neovim with vim.async and vim.pack (0.13 or later)', vim.log.levels.ERROR)
  return
end

require('pep.usercmd').define_default()
