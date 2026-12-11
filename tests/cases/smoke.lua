-- The whole path once: install during init.lua (no UI is coming), the `now` plugin loaded
-- when setup() returns with no blocking wait, a spec file read during init.lua, a trigger,
-- a later plugin, and require() of a lazy one, from init.lua and from a VimEnter autocmd
-- (as a session restored there evaluates options that name plugins).
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

H.write('lua/smoke_specs/beta.lua', { ('return { %q }'):format(H.src('beta.nvim')) })
vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    local ok, mod = pcall(require, 'modly.sub')
    vim.g.at_vimenter = ok and mod.name or tostring(mod)
  end,
})

pep.setup({
  confirm = false,
  specs = {
    'smoke_specs',
    {
      { H.src('alpha.nvim'), cmd = 'AlphaCmd', opts = { x = 1 } },
      { H.src('colory'), load = 'now' },
      { H.src('modly'), cmd = 'ModlyGo' },
      -- Its name would be the parent of vim.pack's folder.
      { 'https://example.invalid/owner/..' },
    },
  },
})
local at_return = H.plugin('colory') and H.plugin('colory').state
vim.cmd.colorscheme('colory')
local modly = require('modly').name

H.after_startup(function()
  H.eq(at_return, 'loaded', 'a now plugin is loaded when setup() returns, with no wait')
  H.eq(H.plugin('beta.nvim') ~= nil, true, 'the spec file was read during init.lua')
  H.eq(vim.g.at_vimenter, 'sub', 'a VimEnter autocmd can require a lazy plugin')
  H.eq(H.plugin('..'), nil, 'a spec named `..` is refused')
  H.eq(H.noted('`%.%.` is no plugin name'), true, 'and says why')
  H.eq(
    H.noted('^installed 4 plugins: alpha.nvim, beta.nvim, colory, modly · in'),
    true,
    'the install says what it did'
  )
  H.eq(vim.g.colors_name, 'colory', 'its colorscheme works right after setup()')
  H.eq(modly, 'modly', 'require() loads a lazy plugin from init.lua')
  H.eq(H.plugin('modly').reason, 'require modly', 'and says why')
  H.eq(H.plugin('alpha.nvim').state, 'pending', 'a trigger plugin waits')
  vim.cmd('AlphaCmd go')
  H.eq(vim.g.alpha_cmd.args, 'go', 'its command loads it and runs the real one')
  H.eq(vim.g.alpha_opts, { x = 1 }, 'opts went to setup()')
  H.wait(function()
    return H.plugin('beta.nvim').state == 'loaded'
  end, 'the later plugin')
  local log = require('pep.log')
  H.wait(function()
    local f = io.open(log.path)
    local text = f and f:read('*a') or ''
    if f then
      f:close()
    end
    return text:find('installed 4 plugins', 1, true) ~= nil
  end, 'the report in the log')
  local text = table.concat(vim.fn.readfile(log.path), '\n')
  H.eq(text:find(' DEBUG ', 1, true), nil, 'no debug lines unless debug is on')
end)
