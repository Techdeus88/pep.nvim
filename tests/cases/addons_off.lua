-- Every add-on of pep's own turned off by its name, over the real defaults: none runs, and
-- plugins install, load and check without them. core_alone.lua does more with `addons = false`.
vim.opt.rtp:prepend(vim.env.PEP_ROOT)
local defaults = vim.deepcopy(require('pep').default_opts.addons)
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
pep.default_opts.addons = defaults

local off = {}
for name in pairs(defaults) do
  off[name] = false
end
pep.setup({ confirm = false, addons = off, specs = { { { H.src('alpha.nvim'), load = 'now' } } } })

H.after_startup(function()
  H.eq(vim.tbl_count(off) > 0, true, 'there are add-ons to turn off')
  H.eq(require('pep.addon').running, {}, 'none runs')
  H.eq(H.plugin('alpha.nvim').state, 'loaded', 'installed and loaded')
  H.eq(pep.check():wait(10000).names, { 'alpha.nvim' }, 'and checked')
end)
