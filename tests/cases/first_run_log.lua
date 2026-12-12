-- A first run reports each plugin as it installs, then how many installed in all.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events, disk = require('pep'), require('pep.events'), require('pep.disk')
local log = require('pep.log')

-- One clone at a time, in order of name: what is on disk at each report is then known.
require('pep.clone').parallel = 1
-- Headless Neovim never gets a UI; pretend one is coming, and send UIEnter by hand.
pep.ui_coming = function()
  return true
end

---@type { name: string, early_on_disk: boolean }[]
local each = {}
events.on('Report', function(d)
  if d.msg:find('^installed [%w.]+ · in %d') then
    local early = vim.uv.fs_stat(vim.fs.joinpath(disk.dir, 'early')) ~= nil
    each[#each + 1] = { name = d.plugin, early_on_disk = early }
  end
end)
local over = false
events.on('Installed', function()
  over = true
  H.eq(#each, 3, 'every plugin was reported before the batch ended')
end)

pep.setup({
  confirm = false,
  debug = true,
  specs = {
    { { H.src('early'), load = 'now' }, { H.src('beta.nvim') }, { H.src('alpha.nvim') }, { H.src('missing') } },
  },
})

H.after_startup(function()
  H.eq(each, {}, 'nothing installs before the UI is up')
  vim.api.nvim_exec_autocmds('UIEnter', {})
  H.wait(function()
    return over and H.plugin('early').state == 'loaded'
  end, 'the batch to install and start')

  H.eq(each, {
    { name = 'alpha.nvim', early_on_disk = false },
    { name = 'beta.nvim', early_on_disk = false },
    { name = 'early', early_on_disk = true },
  }, 'one report for each, as it installs, and none for what failed')
  H.eq(H.noted('^installed 3 plugins · 1 plugin failed: missing · in %d'), true, 'then how many in all')
  H.eq(H.noted('handler failed'), false, 'the check at Installed passed')

  H.wait(function()
    local f = io.open(log.path)
    local text = f and f:read('*a') or ''
    if f then
      f:close()
    end
    return text:find(' INFO  [alpha.nvim] installed alpha.nvim', 1, true) ~= nil
      and text:find(' INFO  [pep] installed 3 plugins', 1, true) ~= nil
      and text:find('[setup] Done: 3 plugins installed', 1, true) ~= nil
  end, 'all of it in pep.log')
end)
