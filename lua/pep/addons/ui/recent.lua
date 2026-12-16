-- What pep just finished with each plugin: installed, updated, built, deleted, or failed to.
-- The Plugins view puts those plugins near the top, under "Just done", so the end of what you
-- asked for is where you can see it. One stays there until the drawer opens again after it
-- has shown: what ended while the drawer was closed waits for the next time it opens.
-- Listening starts with the ui add-on, which loads this file; the view only reads it.

local M = {}

---@class pep.ui.Done
---@field what 'installed'|'updated'|'built'|'deleted'|'install'|'update'|'build'|'delete' a verb in the past
---when it went well; what failed, when it did not
---@field ok boolean
---@field from? string the commit an update moved it from
---@field commits? integer how many commits the update took it
---@field err? string why it failed, where that is known
---@field seen? true it has shown

---@type table<string, pep.ui.Done> by plugin name
local done = {}

---@param name string
---@return pep.ui.Done?
function M.get(name)
  return done[name]
end

--- Read for drawing: what it gives has shown.
---@param name string
---@return pep.ui.Done?
function M.show(name)
  local d = done[name]
  if d then
    d.seen = true
  end
  return d
end

--- The drawer opens: what showed last time it was open goes.
function M.opened()
  for name, d in pairs(done) do
    if d.seen then
      done[name] = nil
    end
  end
end

---@param name string
---@param d pep.ui.Done
function M.set(name, d)
  done[name] = d
end

--- Listen to pep, for as long as the add-on is on.
---@param me pep.Me
function M.start(me)
  local events = require('pep.events')
  ---@type table<string, { from?: string, commits?: integer }> what an update moves from, by name
  local before = {}

  ---@param names string[]
  ---@param what string
  local function failed(names, what)
    for _, name in ipairs(names or {}) do
      local p = require('pep').plugin(name)
      done[name] = { what = what, ok = false, err = p and p.err or nil }
    end
  end

  me.defer(events.on('PackPre', function(d)
    if d.kind == 'update' and d.plugin then
      local u = require('pep').updates and require('pep').updates()[d.name]
      before[d.name] = { from = require('pep.disk').rev(d.plugin), commits = u and u.commits or nil }
    end
  end))
  me.defer(events.on('Pack', function(d)
    local what = ({ install = 'installed', update = 'updated', delete = 'deleted' })[d.kind]
    if what then
      local b = before[d.name] or {}
      before[d.name] = nil
      done[d.name] = { what = what, ok = true, from = b.from, commits = b.commits }
    end
  end))
  me.defer(events.on('Installed', function(d)
    failed(d.failed, 'install')
  end))
  me.defer(events.on('Updated', function(d)
    failed(d.failed, 'update')
  end))
  me.defer(events.on('Deleted', function(d)
    failed(d.failed, 'delete')
  end))
  me.defer(events.on('Build', function(d)
    local name = d.plugin.name
    -- An install or update that builds ends with its build: say that, not only the build.
    local last = done[name]
    if d.ok and last and last.ok and (last.what == 'installed' or last.what == 'updated') then
      return
    end
    done[name] = { what = d.ok and 'built' or 'build', ok = d.ok, err = d.err }
  end))
  me.defer(function()
    done = {}
  end)
end

return M
