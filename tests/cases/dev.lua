-- `dev = true` loads the plugin from setup()'s `dev` folder. Without that option there is
-- no such folder: the spec says so, and the plugin installs from its src as if it had no
-- `dev`, rather than from a folder relative to wherever Neovim was started.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

pep.setup({
  confirm = false,
  specs = { { H.src('alpha.nvim'), dev = true, load = 'now' } },
})

H.after_startup(function()
  local p = H.plugin('alpha.nvim')
  H.eq(p.dir, nil, 'no local folder')
  H.eq(p.state, 'loaded', 'installed from its src, and loaded')
  H.eq(H.noted('`alpha.nvim` sets `dev = true`'), true, 'and the spec says why')
end)
