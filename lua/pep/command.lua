-- :Pep and its subcommands. Each runs as a task of its own, so an update, a clean or a
-- build never holds the editor; what it has to say comes back as a report.
--
--   :Pep                  how many plugins are in each state
--   :Pep check [name..]   fetch each plugin and say which have updates, moving none
--   :Pep update [name..]  update, with vim.pack's review tab; ! applies without it
--   :Pep update pep       update pep itself
--   :Pep get [name..]     all vim.pack.get() tells: branches, tags, where an update goes
--   :Pep restore [name..] back to the commits the lockfile records; ! without asking
--   :Pep sync             install what is missing, clean, then check for updates
--   :Pep clean            delete what no spec names any more; ! without asking
--   :Pep del name..       delete plugins from disk; ! without asking
--   :Pep build name..     run builds again
--   :Pep load name..      load plugins now
--   :Pep log              open this session's log
--
-- Add-ons bring more, and may take one of these over (addon.lua).

local addon = require('pep.addon')
local async = require('pep.async')
local events = require('pep.events')
local state = require('pep.state')
local log = require('pep.log')

local levels = vim.log.levels

local M = {}

--- The plugins a command was given by name; it says which it does not know.
---@param names string[]
---@return pep.Plugin[] found, string[] unknown
function M.plugins(names)
  local found, unknown, seen = {}, {}, {}
  for _, name in ipairs(names) do
    local p = state.plugins[name]
    -- Named twice: once is what you meant.
    if p and not seen[name] then
      found[#found + 1] = p
    elseif not p and not seen[name] then
      unknown[#unknown + 1] = name
    end
    seen[name] = true
  end
  if #unknown > 0 then
    events.report(('no plugin %s'):format(table.concat(unknown, ', ')), levels.WARN)
  end
  return found, unknown
end
local plugins = M.plugins

--- Every plugin's name, to complete.
---@return string[]
function M.plugin_names()
  return vim.tbl_map(function(p)
    return p.name
  end, state.list)
end

-- Commands that hand vim.pack work: they return first, so the command line clears
-- before vim.pack holds the editor.
local heavy = { update = true, get = true, clean = true, restore = true, del = true, sync = true }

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
      log.debug('command', ':Pep %s %s', name, ok and 'done' or ('failed: ' .. tostring(err)))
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
      local strays, broken = disk.orphans()
      local orphans = vim.tbl_map(function(o)
        return o.name
      end, strays)
      local ms = (vim.uv.hrtime() - start) / 1e6
      events.report(require('pep.ops').summary('get', { total = #list, active = active, orphans = orphans, ms = ms }))
      if #broken > 0 then
        events.report(('spec files that are broken: %s'):format(table.concat(broken, ', ')), levels.WARN)
      end
    end
  )
end

function subs.check(args)
  run(
    'check',
    ---@async
    function()
      local names
      if #args > 0 then
        local known = plugins(args)
        if #known == 0 then
          return
        end
        names = vim.tbl_map(function(p)
          return p.name
        end, known)
      end
      require('pep.updates').run(names)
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

function subs.get(args)
  run(
    'get',
    ---@async
    function()
      local named = #args > 0
      local start = vim.uv.hrtime()
      local list, unknown, err = require('pep.disk').info(named and args or nil)
      if #unknown > 0 then
        events.report(('vim.pack does not have: %s'):format(table.concat(unknown, ', ')), levels.WARN)
      end
      if err then
        events.report(('get: %s'):format(err), levels.ERROR)
      end
      if list and #list > 0 then
        events.report(require('pep.ops').got(list, (vim.uv.hrtime() - start) / 1e6, named))
      end
    end
  )
end

--- Delete what no spec names any more, after a yes unless `bang`. Nothing while a spec
--- file is broken.
---@async
---@param bang boolean
local function clean(bang)
  local disk = require('pep.disk')
  local orphans, broken = disk.orphans()
  if #broken > 0 then
    -- Not with ! either: what a broken file names looks dropped, and is not.
    local msg = 'clean: nothing deleted, as plugins of a broken spec file look like strays. Mend it first: %s'
    return events.report(msg:format(table.concat(broken, ', ')), levels.WARN)
  end
  local names = vim.tbl_map(function(o)
    return o.name
  end, orphans)
  if #names == 0 then
    return events.report('nothing to clean')
  end
  local question = ('Delete %s?'):format(table.concat(names, ', '))
  if not bang and not require('pep').ask({ verb = 'Delete', names = names, question = question }) then
    return
  end
  disk.del(names, { force = true })
end

function subs.clean(_, bang)
  run(
    'clean',
    ---@async
    function()
      clean(bang)
    end
  )
end

function subs.restore(args, bang)
  run(
    'restore',
    ---@async
    function()
      local disk = require('pep.disk')
      local list = #args > 0 and plugins(args) or state.list
      local locked, moved = disk.locked(), {}
      for _, p in ipairs(list) do
        -- Read again: a checkout can move behind pep's back.
        p.rev = nil
        if p.path and not p.dir and locked[p.name] and disk.rev(p) ~= locked[p.name] then
          moved[#moved + 1] = p
        end
      end
      if #moved == 0 then
        return events.report('nothing to restore: every plugin is at the commit the lockfile records')
      end
      local names = vim.tbl_map(function(p)
        return p.name
      end, moved)
      local question = ('Move %s back to the commits the lockfile records?'):format(table.concat(names, ', '))
      local ask = not bang and require('pep').confirms()
      if ask and not require('pep').ask({ verb = 'Restore', names = names, question = question }) then
        return
      end
      local start = vim.uv.hrtime()
      local ok, err = disk.update(names, { force = true, target = 'lockfile' })
      local restored, failed = {}, {}
      for _, p in ipairs(moved) do
        p.rev = nil
        if disk.rev(p) == locked[p.name] then
          restored[#restored + 1] = p.name
        else
          failed[#failed + 1] = p.name
        end
      end
      local ops = require('pep.ops')
      local parts = {
        #restored > 0 and ('restored %s: %s'):format(ops.count(#restored, 'plugin'), ops.list(restored))
          or 'nothing restored',
      }
      if #failed > 0 then
        parts[#parts + 1] = ('%s failed: %s'):format(ops.count(#failed, 'plugin'), ops.list(failed))
      end
      parts[#parts + 1] = ('in %.1fs'):format((vim.uv.hrtime() - start) / 1e9)
      local restart = vim.iter(restored):any(function(name)
        return state.plugins[name].state == 'loaded'
      end)
      local line = table.concat(parts, ' · ') .. (restart and ' · restart to use the code you restored' or '')
      events.report(line, #failed > 0 and levels.WARN or nil)
      if not ok then
        events.report(('restore: %s'):format(err), levels.ERROR)
      end
    end
  )
end

function subs.del(args, bang)
  if #args == 0 then
    local usercmd = require('pep.usercmd')
    return events.report(
      ('which plugins? %s; %s deletes those no spec names'):format(usercmd.text('del {name}'), usercmd.text('clean'))
    )
  end
  run(
    'del',
    ---@async
    function()
      local disk = require('pep.disk')
      local keep = package.loaded['pep.keep']
      local names, own = {}, {}
      for _, name in ipairs(args) do
        if keep and keep.kept[name] then
          own[#own + 1] = name
        elseif not vim.list_contains(names, name) then
          names[#names + 1] = name
        end
      end
      if #own > 0 then
        local how = require('pep.usercmd').text('update pep')
        events.report(('pep keeps %s itself: %s'):format(table.concat(own, ', '), how), levels.WARN)
      end
      -- Only what vim.pack has: it raises on a name it does not know.
      local ok, list = disk.get(nil, { info = false })
      local on_disk = {}
      for _, d in ipairs(ok and type(list) == 'table' and list or {}) do
        on_disk[d.spec.name] = true
      end
      local unknown = vim.tbl_filter(function(name)
        return not on_disk[name]
      end, names)
      names = vim.tbl_filter(function(name)
        return on_disk[name]
      end, names)
      if #unknown > 0 then
        events.report(('not on disk: %s'):format(table.concat(unknown, ', ')), levels.WARN)
      end
      if #names == 0 then
        return
      end
      local specced = vim.tbl_filter(function(name)
        return state.plugins[name] ~= nil
      end, names)
      local question = ('Delete %s?'):format(table.concat(names, ', '))
      if #specced > 0 then
        question = question
          .. ('\n%s in your specs, so it installs again on the next start.'):format(
            #specced == 1 and (specced[1] .. ' is') or (table.concat(specced, ', ') .. ' are')
          )
      end
      if not bang and not require('pep').ask({ verb = 'Delete', names = names, question = question }) then
        return
      end
      -- force: a plugin in use this session too; its code stays loaded until a restart.
      local del_ok, err = disk.del(names, { force = true })
      if not del_ok then
        events.report(('del: %s'):format(err), levels.ERROR)
      end
    end
  )
end

function subs.sync(_, bang)
  run(
    'sync',
    ---@async
    function()
      async.pawait(require('pep').install())
      clean(bang)
      events.emit('Synced')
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
  run(
    'load',
    ---@async
    function()
      local loader = require('pep.loader')
      for _, p in ipairs((plugins(args))) do
        if p.state == 'disabled' then
          -- Off with `cond`: you ask for it by name, which outweighs that.
          async.pawait(require('pep').enable(p.name))
        end
        if p.state ~= 'disabled' then
          loader.load(p, 'command', true)
        end
      end
    end
  )
end

function subs.log()
  vim.cmd.split(vim.fn.fnameescape(require('pep.log').path))
end

--- Every subcommand there is now, pep's and the add-ons'.
---@return string[]
local function names()
  local all = vim.tbl_extend('force', {}, subs, addon.commands)
  all[''] = nil
  return vim.tbl_keys(all)
end

--- Run `:Pep {sub} {args}`.
---@param fargs string[]
---@param bang boolean
function M.run(fargs, bang)
  local theirs = addon.commands[fargs[1] or '']
  if theirs then
    log.debug('command', ':Pep%s %s, from an add-on', bang and '!' or '', table.concat(fargs, ' '))
    return run(
      fargs[1] or '(bare)',
      ---@async
      function()
        theirs.run(vim.list_slice(fargs, 2), bang)
      end
    )
  end
  local sub = fargs[1] or 'status'
  local fn = subs[sub]
  log.debug('command', ':Pep%s %s', bang and '!' or '', table.concat(fargs, ' '))
  if not fn then
    local all = names()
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
  local named = { check = true, update = true, build = true, load = true, restore = true }
  local theirs = addon.commands[words[2] or '']
  if n <= 1 then
    res = names()
  elseif theirs then
    res = theirs.complete and theirs.complete() or {}
  elseif named[words[2]] then
    res = M.plugin_names()
    if words[2] == 'update' then
      res[#res + 1] = 'pep'
    end
  elseif words[2] == 'del' or words[2] == 'get' then
    -- What is on disk: your plugins, and those no spec names any more.
    local disk = require('pep.disk')
    local keep = package.loaded['pep.keep']
    local entries = vim.fn.isdirectory(disk.dir) == 1 and vim.fn.readdir(disk.dir) or {}
    res = vim.tbl_filter(function(name)
      return not (keep and keep.kept[name]) and vim.fn.isdirectory(vim.fs.joinpath(disk.dir, name)) == 1
    end, entries)
  else
    res = {}
  end
  table.sort(res)
  return vim.tbl_filter(function(s)
    return vim.startswith(s, lead)
  end, res)
end

return M
