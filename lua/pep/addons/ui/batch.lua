-- The batch of installs under way, for the Plugins view: while it runs, its plugins are
-- installing (under Working) or installed (under Installed), and nothing else, so no row
-- shows how it loads until all of them are in. A batch ends once all of it is installed and,
-- on a first start, once pep has started it too (Done). Listening starts with the ui add-on,
-- which loads this file; the view only reads it.

local M = {}

---@type table<string, true>? the batch's plugins, by name, while it runs
local names
---@type table<string, integer> by name: in what order they finished installing
local finished = {}
local count = 0

--- Whether a batch runs.
---@return boolean
function M.on()
  return names ~= nil
end

--- Whether `name` is in the batch that runs.
---@param name string
---@return boolean
function M.has(name)
  return names ~= nil and names[name] == true
end

--- When `name` finished installing, as a count that grows: the newest is the highest. Nil
--- while it installs, and outside a batch.
---@param name string
---@return integer?
function M.finished(name)
  return names and finished[name]
end

--- Listen to pep, for as long as the add-on is on.
---@param me pep.Me
function M.start(me)
  local events = require('pep.events')
  local started, installed = false, false
  me.defer(events.on('Installing', function(d)
    if not names then
      finished, count = {}, 0
    end
    names, installed = names or {}, false
    for _, name in ipairs(d.names) do
      names[name] = true
    end
  end))
  me.defer(events.on('Activity', function(d)
    local name = d.plugin.name
    if names and names[name] and d.from == 'installing' and d.to ~= 'installing' then
      count = count + 1
      finished[name] = count
    end
  end))
  me.defer(events.on('Installed', function()
    installed = true
    if started then
      names = nil
    end
  end))
  me.defer(events.on('Done', function()
    started = true
    if installed then
      names = nil
    end
  end))
  me.defer(function()
    names = nil
  end)
end

return M
