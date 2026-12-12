-- The stats add-on: more than pep.base_stats(), which pep answers without it.
--   pep.stats()                    base_stats(), and how long each plugin took to load
--   pep.stats({ plugins = true })  and every plugin's record, copied
--   pep.stats({ pack = true })     and what vim.pack has on disk

local disk = require('pep.disk')
local state = require('pep.state')

---@class pep.LoadStat
---@field name string
---@field reason string what loaded it: 'now', 'later', 'event BufReadPost', 'dep of x'
---@field ms number packadd and config together
---@field packadd number
---@field config number

---@class pep.Stats: pep.BaseStats
---@field loads pep.LoadStat[] what loaded, in that order
---@field load_ms number all of them together
---@field plugins? table[]
---@field pack? vim.pack.PlugData[] nil too while vim.pack is busy, or not set up yet

---@class pep.Api
---@field stats? fun(opts?: { plugins?: boolean, pack?: boolean }): pep.Stats

---@return table[]
local function plugins()
  return vim.tbl_map(function(p)
    return {
      name = p.name,
      src = p.src,
      version = p.version,
      spec = vim.deepcopy(p.data),
      origin = p.origin, -- what you declared, and where
      load = p.load,
      when = p.when,
      deps = p.deps,
      state = p.state,
      reason = p.reason,
      order = p.order, -- what happened this session
      path = p.path,
      rev = p.rev,
      err = p.err,
    }
  end, state.list)
end

---@async
---@param me pep.Me
return function(me)
  local loads, total = {}, 0 ---@type pep.LoadStat[], number

  me.offer('stats', function(opts)
    opts = opts or {}
    local s = require('pep').base_stats() --[[@as pep.Stats]]
    s.loads, s.load_ms = vim.deepcopy(loads), total
    if opts.plugins then
      s.plugins = plugins()
    end
    -- No git. Not while vim.pack is writing, nor before pep's own first call to it: that
    -- one reads the lockfile for the whole session, so a get() ahead of it, from a
    -- dashboard on a first start, makes vim.pack clone over what pep installs and then
    -- delete it.
    if opts.pack and disk.idle() then
      local ok, list = pcall(vim.pack.get, nil, { info = false })
      s.pack = ok and list or nil
    end
    return s
  end)

  for _, d in me.events('Load') do
    local ms = d.ms.packadd + d.ms.config
    total = total + ms
    loads[#loads + 1] = {
      name = d.plugin.name,
      reason = d.reason,
      ms = ms,
      packadd = d.ms.packadd,
      config = d.ms.config,
    }
  end
end
