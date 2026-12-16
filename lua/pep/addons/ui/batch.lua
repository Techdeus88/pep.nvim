-- The batch of installs under way, for the Plugins view: while it runs, its plugins are
-- installing (under Working) or installed (under Installed), and nothing else, so no row
-- shows how it loads until all of them are in. A batch ends once all of it is installed and,
-- on a first start, once pep has started it too (Done). Listening starts with the ui add-on,
-- which loads this file; the view only reads it.
--
-- Then, while the drawer shows, its rows take their places in load order still as installed,
-- and turn to what they are now one at a time, bottom up: first those that load at startup,
-- then those that load right after, then the rest. `pace` says how long each takes, from the
-- slow end of its range for a few to the quick end for ten or more.

local M = {}

---@type table<string, true>? the batch's plugins, by name, while it runs
local names
---@type table<string, integer> by name: in what order they finished installing
local finished = {}
local count = 0
local number = 0 -- of the batch, counted from the first

--- Which batch it is, or was while its rows still turn: a new one is followed anew.
---@return integer
function M.number()
  return number
end

--- Each phase of the turn to how they are now, by where they load: ms per plugin, the
--- quickest and the slowest.
M.pace = { now = { 300, 500 }, later = { 100, 300 }, trigger = { 50, 100 } }

---@type table<string, true>? by name: what still looks installed, once the batch is over
local hidden
local lead ---@type string? the one that just turned, or turns next: the cursor is on it
local turning ---@type vim.async.Task?

--- Whether `name` still looks installed, its batch over.
---@param name string
---@return boolean
function M.hidden(name)
  return hidden ~= nil and hidden[name] == true
end

--- Whether rows still turn to how they are now.
---@return boolean
function M.turning()
  return hidden ~= nil
end

--- The plugin whose row the cursor follows while they turn.
---@return string?
function M.lead()
  return hidden and lead or nil
end

--- How long each of `n` plugins takes to turn, in ms.
---@param range { [1]: integer, [2]: integer }
---@param n integer
---@return integer
local function step(range, n)
  local quick, slow = range[1], range[2]
  return math.floor(slow - (slow - quick) * math.min(1, math.max(0, (n - 1) / 9)) + 0.5)
end

--- Turn the batch's rows, phase by phase, bottom up.
---@async
---@param phases string[][] names, top down, of now, later and the rest
local function turn(phases)
  local async = require('pep.async')
  for i, kind in ipairs({ 'now', 'later', 'trigger' }) do
    local list = phases[i]
    local ms = step(M.pace[kind], #list)
    for j = #list, 1, -1 do
      lead = list[j]
      async.sleep(ms)
      if hidden then
        hidden[list[j]] = nil
      end
    end
  end
  hidden, lead = nil, nil
end

--- The batch's plugins, as the Plugins view lists them, in its three phases.
---@param batch table<string, true>
---@return string[][]
local function phases(batch)
  local view = require('pep.addons.ui.plugins')
  local sorted, at = view.sorted(require('pep').plugins())
  local list = { {}, {}, {} }
  for _, p in ipairs(sorted) do
    if batch[p.name] and p.state ~= 'failed' then
      local where = at[p.name]
      table.insert(list[where == 1 and 1 or where == 2 and 2 or 3], p.name)
    end
  end
  return list
end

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
---@param visible fun(): boolean whether the drawer shows: only then do rows turn one by one
function M.start(me, visible)
  local events = require('pep.events')
  local started, installed = false, false

  --- The batch is over.
  local function over()
    local batch = names --[[@as table<string, true>]]
    names = nil
    if not visible() then
      return
    end
    local list = phases(batch)
    hidden = {}
    for _, these in ipairs(list) do
      for _, name in ipairs(these) do
        hidden[name] = true
      end
    end
    if next(hidden) == nil then
      hidden = nil
      return
    end
    turning = me.task('turn', turn, list)
  end

  me.defer(events.on('Installing', function(d)
    if not names then
      finished, count, number = {}, 0, number + 1
      -- A new batch: what still turns from the last is as it is now.
      if turning and not turning:completed() then
        turning:close()
      end
      hidden, lead = nil, nil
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
    if started and names then
      over()
    end
  end))
  me.defer(events.on('Done', function()
    started = true
    if installed and names then
      over()
    end
  end))
  me.defer(function()
    names, hidden, lead = nil, nil, nil
  end)
end

return M
