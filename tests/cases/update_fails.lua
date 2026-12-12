-- A forced update whose checkout fails: vim.pack says PackChangedPre for the plugin and
-- never PackChanged, so pep ends its `updating` when vim.pack is done applying.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

local src, dir = H.own('gamma')
local beta_src, beta_dir = H.own('beta.nvim')
local ended = {} ---@type table[] every Updated so far
local began = {}
events.on('Updated', function(d)
  ended[#ended + 1] = d
end)
events.on('Activity', function(d)
  if d.to == 'updating' then
    began[#began + 1] = d.plugin.name
  end
end)
pep.setup({
  confirm = false,
  specs = {
    {
      { src, name = 'gamma', cmd = 'GammaGo' },
      { beta_src, name = 'beta.nvim', cmd = 'BetaGo' },
    },
  },
})

H.after_startup(function()
  local gamma, beta = H.plugin('gamma'), H.plugin('beta.nvim')
  H.commit(dir, 'new')
  H.commit(beta_dir, 'new')
  -- Git refuses to check out while another process seems to hold the index.
  local lock = vim.fs.joinpath(gamma.path, '.git', 'index.lock')
  vim.fn.writefile({}, lock)

  vim.cmd('Pep! update')
  H.wait(function()
    return #ended == 1
  end, 'the update to end', 15000)
  table.sort(began)
  H.eq(began, { 'beta.nvim', 'gamma' }, 'both started updating')
  H.eq({ ended[1].updated, ended[1].failed }, { { 'beta.nvim' }, { 'gamma' } }, 'one moved, one failed')
  H.wait(function()
    return gamma.activity == nil
  end, 'gamma to stop updating', 2000)
  H.eq(beta.activity, nil, 'nor is beta')

  -- The next update starts afresh.
  vim.fn.delete(lock)
  vim.cmd('Pep! update gamma')
  H.wait(function()
    return #ended == 2
  end, 'the second update', 15000)
  H.eq(ended[2].updated, { 'gamma' }, 'with the lock gone it updates')
  vim.wait(100)
  H.eq(gamma.activity, nil, 'and ends')
end)
