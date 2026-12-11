-- :Pep restore moves a checkout that strayed from the lockfile back to its commit, and
-- leaves the lockfile as it was. With nothing strayed, it says so.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

local src, dir = H.own('gamma')
pep.setup({
  confirm = false,
  specs = { { { src, name = 'gamma', cmd = 'GammaGo' }, { H.src('alpha.nvim'), cmd = 'AlphaCmd' } } },
})

H.after_startup(function()
  local disk = require('pep.disk')
  local gamma = H.plugin('gamma')
  local locked = H.task(disk.locked).gamma
  H.eq(locked ~= nil and disk.rev(gamma) == locked, true, 'installed at the commit the lockfile records')

  vim.cmd('Pep restore')
  H.wait(function()
    return H.noted('^nothing to restore')
  end, 'nothing to restore yet')

  -- The checkout moves on behind pep's back.
  H.commit(dir, 'new')
  H.sh({ 'git', 'fetch', '-q', 'origin' }, gamma.path)
  H.sh({ 'git', 'checkout', '-q', 'FETCH_HEAD' }, gamma.path)
  gamma.rev = nil
  H.eq(disk.rev(gamma) ~= locked, true, 'it strayed')

  -- confirm = false: no question.
  vim.cmd('Pep restore')
  H.wait(function()
    return H.noted('^restored 1 plugin: gamma · in')
  end, 'the restore', 15000)
  gamma.rev = nil
  H.eq(disk.rev(gamma), locked, 'back at the lockfile commit')
  H.eq(H.task(disk.locked).gamma, locked, 'the lockfile as it was')
end)
