-- pep alone: with `addons = false`, and its add-ons not even loadable, it installs, builds,
-- loads, checks, updates and cleans, and vim.pack's own output is left as it is.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

table.insert(package.loaders, 1, function(name)
  if name:find('^pep%.addons') then
    error('pep asked for ' .. name)
  end
end)

local echo = vim.api.nvim_echo
local swapped = false
vim.api.nvim_create_autocmd('PackChangedPre', {
  callback = function()
    swapped = swapped or vim.api.nvim_echo ~= echo
  end,
})

local src, dir = H.own('gamma')
pep.setup({
  confirm = false,
  addons = false,
  specs = {
    {
      { H.src('alpha.nvim'), load = 'now' },
      {
        src,
        name = 'gamma',
        cmd = 'GammaGo',
        build = function()
          vim.g.built = (vim.g.built or 0) + 1
        end,
      },
    },
  },
})

H.after_startup(function()
  H.eq(H.plugin('alpha.nvim').state, 'loaded', 'installed and loaded')
  H.wait(function()
    return vim.g.built == 1
  end, 'the build')
  for _, name in ipairs({ 'components', 'progress', 'messages' }) do
    H.eq(pep[name], nil, 'no pep.' .. name)
  end
  H.eq(pep.base_stats().count, 2, 'base_stats() is always there')
  H.eq(pep.stats().count, 2, 'and stats(), with no add-on')
  H.eq(#pep.plugins(), 2, 'and so is plugins()')

  -- A check finds an update, and moves nothing.
  H.eq(vim.fn.getcompletion('Pep check ', 'cmdline'), { 'alpha.nvim', 'gamma' }, ':Pep check completes plugins')
  local disk, gamma = require('pep.disk'), H.plugin('gamma')
  local function at()
    gamma.rev = nil
    return disk.rev(gamma)
  end
  local before = at()
  H.commit(dir, 'new')
  vim.cmd('Pep check')
  H.wait(function()
    return H.noted('^1 update: gamma %(1 commit%) · in')
  end, 'the check', 15000)
  H.eq(pep.updates().gamma.commits, 1, 'pep.updates() has what it found')
  H.eq(at(), before, 'and gamma is where it was')

  vim.cmd('Pep! update gamma')
  H.wait(function()
    return H.noted('^updated 1 plugin: gamma')
  end, 'the update', 15000)
  H.wait(function()
    return vim.g.built == 2
  end, 'its build')
  H.eq(at(), H.sh({ 'git', 'rev-parse', 'HEAD' }, dir), 'gamma moved')
  H.eq(pep.updates(), {}, 'which settles what the check found')
  H.eq({ pep.load('gamma'), gamma.state }, { true, 'loaded' }, 'and it loads when asked')

  vim.cmd('Pep! sync')
  H.wait(function()
    return H.noted('^nothing to clean')
  end, 'sync to clean')
  H.wait(function()
    return H.noted('^2 plugins up to date · in')
  end, 'and to check', 15000)
  H.eq(swapped, false, 'what vim.pack prints was left alone')
end)
