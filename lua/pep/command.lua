-- :Pep and its subcommands. Each runs as a task of its own, so an update, a clean or a
-- build never holds the editor; what it has to say comes back as a report.
--
--   :Pep                  how many plugins are in each state
--   :Pep update [name..]  update, with vim.pack's review tab; ! applies without it
--   :Pep update pep       update pep itself
--   :Pep clean            delete what no spec names any more; ! without asking
--   :Pep build name..     run builds again
--   :Pep load name..      load plugins now
--   :Pep log              open pep's log

local async = require('pep.async')
local events = require('pep.events')
local state = require('pep.state')

local levels = vim.log.levels

local M = {}

---@param names string[]
---@return pep.Plugin[] found, string[] unknown
local function plugins(names)
  local found, unknown = {}, {}
  for _, name in ipairs(names) do
    local p = state.plugins[name]
    if p then
      found[#found + 1] = p
    else
      unknown[#unknown + 1] = name
    end
  end
  if #unknown > 0 then
    events.report(('no plugin %s'):format(table.concat(unknown, ', ')), levels.WARN)
  end
  return found, unknown
end

-- Commands that hand vim.pack work: they return first, so the command line clears
-- before vim.pack holds the editor.
local heavy = { update = true, clean = true }

--- A subcommand's work, as a task; an error in it is reported, never raised at you.
---@param name string
---@param fn async fun()
local function run(name, fn)
  async.spawn(
    'pep :' .. name,
    ---@async
    function()
      if heavy[name] then
        async.tick()
      end
      local ok, err = pcall(fn)
      if not ok and err ~= 'closed' then
        events.report((':%s: %s'):format(name, err), levels.ERROR)
      end
    end
  )
end

---@type table<string, fun(args: string[], bang: boolean)>
local subs = {}

function subs.status()
  run(
    'status',
    ---@async
    function()
      local counts = {}
      for _, p in ipairs(state.list) do
        counts[p.state] = (counts[p.state] or 0) + 1
      end
      local parts = {}
      for _, s in ipairs({ 'loaded', 'pending', 'loading', 'failed', 'disabled', 'registered' }) do
        if counts[s] then
          parts[#parts + 1] = ('%d %s'):format(counts[s], s)
        end
      end
      events.report(#parts > 0 and table.concat(parts, ' · ') or 'no plugins')
      -- And what vim.pack has on disk, which includes what no spec names any more.
      local disk = require('pep.disk')
      local start = vim.uv.hrtime()
      local ok, list = disk.get(nil, { info = false })
      if not ok then
        return events.report(('vim.pack: %s'):format(list), levels.WARN)
      end
      ---@cast list vim.pack.PlugData[]
      local active = 0
      for _, d in ipairs(list) do
        active = active + (d.active and 1 or 0)
      end
      local orphans = vim.tbl_map(function(o)
        return o.name
      end, disk.orphans())
      local ms = (vim.uv.hrtime() - start) / 1e6
      events.report(require('pep.ops').summary('get', { total = #list, active = active, orphans = orphans, ms = ms }))
    end
  )
end

function subs.update(args, bang)
  if args[1] == 'pep' and #args == 1 then
    require('pep.keep').update_now(not bang and require('pep').confirms())
    return
  end
  run(
    'update',
    ---@async
    function()
      local names = #args > 0 and vim.tbl_map(function(p)
        return p.name
      end, (plugins(args))) or nil
      if names and #names == 0 then
        return
      end
      local ok, err = require('pep.disk').update(names, { force = bang or not require('pep').confirms() })
      if not ok then
        events.report(('update: %s'):format(err), levels.ERROR)
      end
    end
  )
end

function subs.clean(_, bang)
  run(
    'clean',
    ---@async
    function()
      local disk = require('pep.disk')
      local names = vim.tbl_map(function(o)
        return o.name
      end, disk.orphans())
      if #names == 0 then
        return events.report('nothing to clean')
      end
      local question = ('Delete %s?'):format(table.concat(names, ', '))
      if not bang and not require('pep').ask_async({ verb = 'Delete', names = names, question = question }) then
        return
      end
      disk.del(names, { force = true })
    end
  )
end

function subs.build(args)
  local build = require('pep.build')
  for _, p in ipairs((plugins(args))) do
    if not p.data.build then
      events.report(('`%s` has no build'):format(p.name), levels.WARN)
    elseif not build.start(p) then
      events.report(('`%s` is not installed'):format(p.name), levels.WARN)
    end
  end
end

function subs.load(args)
  local loader = require('pep.loader')
  for _, p in ipairs((plugins(args))) do
    loader.load(p, 'command')
  end
end

function subs.log()
  vim.cmd.split(vim.fn.fnameescape(require('pep.log').path))
end

--- Run `:Pep {sub} {args}`.
---@param fargs string[]
---@param bang boolean
function M.run(fargs, bang)
  local sub = fargs[1] or 'status'
  local fn = subs[sub]
  if not fn then
    local all = vim.tbl_keys(subs)
    table.sort(all)
    return events.report(('no subcommand `%s`; there are %s'):format(sub, table.concat(all, ', ')), levels.WARN)
  end
  fn(vim.list_slice(fargs, 2), bang)
end

--- Complete the subcommand, then plugin names for those that take them.
---@param lead string
---@param line string
---@return string[]
function M.complete(lead, line)
  local words = vim.split(line, '%s+', { trimempty = true })
  local n = #words - (lead == '' and 0 or 1)
  local res
  if n <= 1 then
    res = vim.tbl_keys(subs)
  elseif words[2] == 'update' or words[2] == 'build' or words[2] == 'load' then
    res = vim.tbl_map(function(p)
      return p.name
    end, state.list)
    if words[2] == 'update' then
      res[#res + 1] = 'pep'
    end
  else
    res = {}
  end
  table.sort(res)
  return vim.tbl_filter(function(s)
    return vim.startswith(s, lead)
  end, res)
end

return M
