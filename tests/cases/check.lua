-- The updates add-on: :Pep check fetches every plugin and says which have updates, with how many commits,
-- moving none. A fetch that fails says why. An update settles what the check found.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

local src, dir = H.own('gamma')
local beta_src, beta_dir = H.own('beta.nvim')
local checking, checked
events.on('Checking', function(d)
  checking = d
end)
events.on('Checked', function(d)
  checked = d
end)
pep.setup({
  confirm = false,
  addons = { updates = true },
  specs = {
    {
      { src, name = 'gamma', cmd = 'GammaGo' },
      { beta_src, name = 'beta.nvim', cmd = 'BetaGo' },
      { H.src('alpha.nvim'), cmd = 'AlphaCmd' },
    },
  },
})

H.after_startup(function()
  local disk = require('pep.disk')
  local gamma = H.plugin('gamma')
  local before = disk.rev(gamma)
  H.commit(dir, 'one')
  H.commit(dir, 'two')
  -- beta's origin is gone: its fetch fails for good, and is not tried again.
  vim.fn.delete(beta_dir, 'rf')

  local t = vim.uv.hrtime()
  vim.cmd('Pep check')
  H.eq((vim.uv.hrtime() - t) / 1e6 < 200, true, ':Pep check returns at once')
  H.wait(function()
    return checked ~= nil
  end, 'the check to end', 15000)

  local names = vim.list_slice(checking.names)
  table.sort(names)
  H.eq(names, { 'alpha.nvim', 'beta.nvim', 'gamma' }, 'Checking names what it fetches')
  H.eq(pep.updates().gamma and pep.updates().gamma.commits, 2, 'gamma is two commits behind')
  H.eq(pep.updates()['alpha.nvim'], nil, 'alpha is up to date')
  H.eq({ checked.updates, checked.failed }, { { 'gamma' }, { 'beta.nvim' } }, 'Checked: what has updates, what failed')
  H.eq(
    H.noted('^1 update: gamma %(2 commits%) · 1 plugin could not be fetched: beta%.nvim · in'),
    true,
    'one line says what it found'
  )
  H.eq(H.noted('^could not fetch `beta%.nvim`: .'), true, 'and why a fetch failed')
  gamma.rev = nil
  H.eq(disk.rev(gamma), before, 'a check moves nothing')
  H.eq(gamma.activity, nil, 'and leaves no activity behind')

  vim.cmd('Pep! update gamma')
  H.wait(function()
    return H.noted('updated 1 plugin: gamma')
  end, 'the update')
  H.wait(function()
    return pep.updates().gamma == nil
  end, 'the update to settle what the check found')

  -- As a function: a task, which closes like any other.
  local task = pep.check({ 'gamma' })
  H.wait(function()
    return task:completed()
  end, 'pep.check() to end')
  H.eq(pep.updates().gamma, nil, 'gamma is up to date')
end)
