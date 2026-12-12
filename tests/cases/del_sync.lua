-- :Pep del deletes plugins from disk after a yes, and says what it cannot find. :Pep sync
-- installs what your specs list and the disk lacks (a plugin deleted this session, one
-- whose install failed, which then starts), cleans, and checks with the updates add-on on.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

-- Not there at startup, so its install fails.
local late = vim.fs.joinpath(H.home, 'repos', 'late')
local asked
events.answer('Ask', function(d)
  asked = d
  return false
end)
pep.setup({
  confirm = false,
  addons = { updates = true },
  specs = {
    {
      { H.src('alpha.nvim'), cmd = 'AlphaCmd' },
      { H.src('beta.nvim'), cmd = 'BetaGo' },
      { 'file://' .. late, name = 'late', cmd = 'LateGo' },
    },
  },
})

H.after_startup(function()
  local disk = require('pep.disk')
  local function on_disk(name)
    return vim.uv.fs_stat(vim.fs.joinpath(disk.dir, name)) ~= nil
  end
  H.eq(H.plugin('late').state, 'failed', 'its repo is not there yet')

  vim.cmd('Pep del')
  H.eq(H.noted('^which plugins%?'), true, 'with no names, :Pep del says how')

  vim.cmd('Pep del alpha.nvim')
  H.wait(function()
    return asked ~= nil
  end, 'the question')
  H.eq(asked.names, { 'alpha.nvim' }, 'it asks first')
  vim.wait(100)
  H.eq(on_disk('alpha.nvim'), true, 'and a no keeps it')

  vim.cmd('Pep! del beta.nvim nope')
  H.wait(function()
    return H.noted('^deleted 1 plugin: beta%.nvim')
  end, 'the delete')
  H.eq(H.noted('^not on disk: nope'), true, 'it says what it could not find')
  H.eq(on_disk('beta.nvim'), false, 'beta is gone from disk')
  H.eq(H.plugin('beta.nvim').state, 'pending', 'its record stays: a spec lists it')

  -- The missing repo turns up.
  vim.fn.mkdir(vim.fs.dirname(late), 'p')
  H.sh({ 'git', 'clone', '-q', vim.fs.joinpath(vim.env.PEP_FIXTURES, 'gamma'), late })
  vim.cmd('Pep! sync')
  H.wait(function()
    return H.noted('up to date · in')
  end, 'sync to end with its check', 20000)
  H.eq(on_disk('beta.nvim'), true, 'sync installs beta again')
  H.eq(H.plugin('beta.nvim').state, 'pending', 'which stays as it was')
  H.eq(on_disk('late'), true, 'and the one whose install failed')
  H.eq(H.plugin('late').state, 'pending', 'which then starts')
  H.eq(H.noted('^nothing to clean'), true, 'it cleans')
end)
