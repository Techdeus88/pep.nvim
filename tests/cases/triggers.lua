-- Each trigger loads its plugin and replays: a command with its range, bang and args;
-- a key, fed again; an event, replaying only the autocmds the plugin added.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

pep.setup({
  confirm = false,
  specs = {
    {
      { H.src('alpha.nvim'), cmd = 'AlphaCmd' },
      { H.src('delta.nvim'), keys = { 'gD' } },
      { H.src('gamma'), event = 'User GammaGo' },
      { H.src('cargo'), event = 'BufReadPost' },
    },
  },
})

H.after_startup(function()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'one', 'two', 'three' })
  vim.cmd('1,2AlphaCmd! a\\ b')
  H.eq(vim.g.alpha_cmd, { args = 'a\\ b', bang = true, range = 2 }, 'a command replays as typed')
  H.press('gD')
  H.eq(vim.g.delta_own, 1, 'a key replays to the mapping the plugin made')
  vim.api.nvim_exec_autocmds('User', { pattern = 'GammaGo' })
  H.eq(vim.g.gamma_user, 1, 'an event replays to what the plugin added, once')
  local file = vim.fs.joinpath(H.home, 'Cargo.toml')
  H.write(file, { '[package]' })
  vim.cmd.edit(file)
  H.eq(vim.g.cargo_read, 1, 'BufReadPost replays to a pattern autocmd the plugin added')
end)
