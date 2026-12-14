-- The stats add-on, and its pep.stats({ pack = true }) on a first start, as a dashboard asks for it while the batch
-- still waits for the UI. vim.pack's first call installs what the lockfile lists: one from
-- stats() would be that call, ahead of the batch.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events, disk = require('pep'), require('pep.events'), require('pep.disk')

-- Headless Neovim never gets a UI; pretend one is coming, and send UIEnter by hand.
pep.ui_coming = function()
  return true
end

local installed ---@type { names: string[], failed: string[] }?
events.on('Installed', function(d)
  installed = d
end)

pep.setup({
  confirm = false,
  addons = { stats = true },
  specs = {
    {
      { H.src('early'), load = 'now' },
      { H.src('beta.nvim') },
      { H.src('alpha.nvim'), cmd = 'AlphaCmd' },
      { H.src('gamma'), enabled = false },
    },
  },
})

H.after_startup(function()
  H.eq(H.plugin('early').state, 'registered', 'the batch waits for the UI')
  H.eq(pep.stats({ pack = true }).pack, nil, 'no pack list before vim.pack is set up')

  vim.api.nvim_exec_autocmds('UIEnter', {})
  H.wait(function()
    return installed ~= nil and H.plugin('beta.nvim').state == 'loaded'
  end, 'the batch to install and start')
  H.eq(installed and installed.failed, {}, 'everything installed')
  for _, name in ipairs({ 'early', 'beta.nvim' }) do
    H.eq(vim.uv.fs_stat(vim.fs.joinpath(disk.dir, name, 'plugin')) ~= nil, true, name .. ' is still on disk')
  end
  H.eq(H.plugin('early').state, 'loaded', 'and loaded')

  local names = vim.tbl_map(function(d)
    return d.spec.name
  end, pep.stats({ pack = true }).pack or {})
  H.eq(vim.list_contains(names, 'early') and vim.list_contains(names, 'beta.nvim'), true, 'then stats() lists them')

  H.wait(function()
    return #pep.stats().loads == 2
  end, 'both loads')
  local s = pep.stats({ plugins = true })
  H.eq({ s.loads[1].name, s.loads[1].reason }, { 'early', 'now' }, 'what loaded first, and why')
  local sum = s.loads[1].ms + s.loads[2].ms
  H.eq(math.abs(s.load_ms - sum) < 1e-6 and sum > 0, true, 'how long they took, and in all')
  H.eq({ #s.plugins, s.count, s.source }, { 4, 4, 'os' }, 'their records, and all of base_stats()')
  H.eq({ s.now, s.later, s.trigger, s.disabled }, { 1, 1, 1, 1 }, 'how many load now, later, on a trigger, or are off')
end)
