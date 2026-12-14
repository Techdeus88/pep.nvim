-- Several specs of one plugin. `opts = false` holds until another spec gives opts; and
-- `{ lhs, false }` in `keys` drops a key an earlier spec has, in its modes.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

local ran = {}
local function key(name)
  return function()
    ran[#ran + 1] = name
  end
end
vim.g.mapleader = ' '
pep.setup({
  confirm = false,
  specs = {
    {
      { H.src('alpha.nvim'), load = 'now', opts = false },
      { H.src('alpha.nvim'), event = 'User Never' },
      { H.src('pairy'), load = 'now', main = 'other', opts = false },
      { H.src('pairy'), opts = { on = true } },
      -- One key of two gone, one gone in one of its modes, one for a filetype.
      {
        H.src('delta.nvim'),
        keys = {
          { '<leader>a', key('a') },
          { '<leader>b', key('b') },
          { '<leader>c', key('c'), mode = { 'n', 'x' } },
          { '<leader>d', key('d'), ft = { 'zig', 'lua' } },
          '<leader>e',
        },
      },
      {
        H.src('delta.nvim'),
        keys = {
          { '<Leader>a', false },
          { '<leader>c', false, mode = 'x' },
          { '<leader>d', false, ft = 'zig' },
          { '<leader>e', false },
        },
      },
      -- All of them gone: no trigger is left.
      { H.src('gamma'), keys = { 'gG', { 'gH', key('h') } } },
      { H.src('gamma'), keys = { { 'gG', false }, { 'gH', false } } },
      -- Off, then given again.
      { H.src('opy'), keys = { { 'gO', key('old') } } },
      { H.src('opy'), keys = { { 'gO', false } } },
      { H.src('opy'), keys = { { 'gO', key('new') } } },
      -- Of a plugin that loads on its own.
      { H.src('vimmy'), load = 'now', keys = { { 'gV', key('v') }, { 'gW', key('w') } } },
      { H.src('vimmy'), keys = { { 'gV', false } } },
    },
  },
})

---@param lhs string
---@param mode? string
---@return boolean
local function mapped(lhs, mode)
  return vim.fn.maparg(lhs, mode or 'n') ~= '' or next(vim.fn.maparg(lhs, mode or 'n', false, true)) ~= nil
end

H.after_startup(function()
  H.eq(vim.g.alpha_opts, nil, 'opts = false, then a spec without opts: no setup()')
  H.eq(H.plugin('alpha.nvim').data.opts, false, 'it is still false')
  H.eq(vim.g.pairy_opts, { on = true }, 'opts = false, then opts: those')

  local function keys()
    return { mapped(' a'), mapped(' b'), mapped(' c'), mapped(' c', 'x'), mapped(' e') }
  end
  H.eq(keys(), { false, true, true, false, false }, 'the keys that wait for it')
  for ft, has in pairs({ zig = false, lua = true }) do
    vim.cmd.enew()
    vim.bo.filetype = ft
    H.eq(mapped(' d'), has, 'a key with ft, in ' .. ft)
  end
  H.eq(H.noted('cannot map'), false, 'no key failed to map')
  H.press(' b')
  H.eq(ran, { 'b' }, 'one loads it and runs')
  H.eq(keys(), { false, true, true, false, false }, 'and the keys it has once loaded')

  H.eq({ mapped('gG'), mapped('gH') }, { false, false }, 'all dropped')
  H.wait(function()
    return H.plugin('gamma').state == 'loaded'
  end, 'a plugin with no key left to load as one without keys does')
  H.press('gO')
  H.eq(ran, { 'b', 'new' }, 'given again after that')
  H.eq({ mapped('gV'), mapped('gW') }, { false, true }, 'of a plugin that loads on its own')
end)
