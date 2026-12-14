-- A full vim.pack.get(): of one plugin, of several, of every one, as :Pep get and pep.get().
-- A few at a time, so the editor runs in between.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local disk = require('pep.disk')
local events = require('pep.events')
local pep = require('pep')

local src, dir = H.own('gamma')
H.sh({ 'git', '-c', 'tag.gpgsign=false', 'tag', '-f', 'v1.2.0' }, dir)
H.sh({ 'git', 'branch', 'side' }, dir)
local names = { 'alpha.nvim', 'beta.nvim', 'cargo', 'cmdy', 'entery', 'oncy', 'opy', 'vimmy' }
local specs = { { src, name = 'gamma', cmd = 'GammaGo' } }
for _, name in ipairs(names) do
  specs[#specs + 1] = { H.src(name), event = 'User Never' }
end
pep.setup({ confirm = false, specs = { specs } })

--- The task's result.
---@param task vim.async.Task
---@return any
local function result(task)
  return (task:wait(10000))
end
---@param list vim.pack.PlugData[]
---@return string[]
local function named(list)
  return vim.tbl_map(function(d)
    return d.spec.name
  end, list)
end

H.after_startup(function()
  local gamma = H.plugin('gamma')
  local at = disk.rev(gamma)

  -- One: what vim.pack itself says, whole.
  local list = result(pep.get('gamma'))
  H.eq(list, vim.pack.get({ 'gamma' }), 'what vim.pack.get() gives')
  H.eq({ list[1].branches, list[1].tags }, { { 'main', 'side' }, { 'v1.2.0' } }, 'its branches and tags')
  H.eq({ list[1].rev, list[1].rev_to }, { at, at }, 'where it is, and where an update goes')
  H.eq(gamma.got, list[1], 'on its record too')

  -- Several, in the order asked; a name twice is one.
  H.eq(named(result(pep.get({ 'opy', 'gamma', 'alpha.nvim', 'opy' }))), { 'opy', 'gamma', 'alpha.nvim' }, 'several')

  -- Every one, a few at a time, with the editor running in between.
  local calls, between = {}, 0
  local off = events.on('PackOp', function(d)
    if d.op == 'get' and d.names then
      calls[#calls + 1] = #d.names
      vim.schedule(function()
        between = #calls == 1 and 1 or between
      end)
    end
  end)
  list = result(pep.get())
  off()
  H.eq(#list, #names + 1, 'every plugin')
  H.eq(
    vim.iter(list):all(function(d)
      return d.branches ~= nil and d.tags ~= nil and d.rev_to ~= nil
    end),
    true,
    'each in full'
  )
  H.eq({ calls, between }, { { 8, 1 }, 1 }, 'in two calls')

  -- What an update would do is as of the last fetch, unless it is asked to fetch.
  H.commit(dir, 'new')
  local head = H.sh({ 'git', 'rev-parse', 'HEAD' }, dir)
  H.eq(result(pep.get('gamma'))[1].rev_to, at, 'no fetch')
  H.eq(result(pep.get('gamma', { offline = false }))[1].rev_to, head, 'with one')

  vim.cmd('Pep get gamma')
  H.wait(function()
    return H.noted(('^got gamma: %s → %s · 2 branches · 1 tag · in '):format(at:sub(1, 7), head:sub(1, 7)))
  end, ':Pep get of one')
  vim.cmd('Pep get gamma opy')
  H.wait(function()
    return H.noted('^got 2 plugins: gamma, opy · 1 has an update: gamma · in ')
  end, 'of two')
  vim.cmd('Pep get')
  H.wait(function()
    return H.noted('^got 9 plugins · 1 has an update: gamma · in ')
  end, 'of every one')

  -- One it does not have is told, and the rest still come.
  vim.cmd('Pep get nope opy')
  H.wait(function()
    return H.noted('^vim.pack does not have: nope') and H.noted('^got opy: ')
  end, 'a name there is not')
  H.eq(result(pep.get('nope')), {}, 'alone: nothing')
  -- One whose repo is broken does not spoil the others.
  vim.fn.rename(gamma.path .. '/.git', gamma.path .. '/.git.away')
  vim.cmd('Pep get gamma opy')
  H.wait(function()
    return H.noted('^got 2 plugins: gamma, opy · could not read: gamma')
  end, 'a broken one')
  vim.fn.rename(gamma.path .. '/.git.away', gamma.path .. '/.git')

  H.eq(vim.tbl_contains(vim.fn.getcompletion('Pep get ga', 'cmdline'), 'gamma'), true, 'completes')
  -- An update makes what it told stale.
  vim.cmd('Pep! update gamma')
  H.wait(function()
    return H.noted('^updated 1 plugin: gamma')
  end, 'the update')
  H.eq(gamma.got, nil, 'so it is gone')
end)
