-- The batch of installs under way, for the Plugins view. While it runs, every row stays where
-- it is, in load order, and only says how far its plugin is: queued, installing, installed.
-- None shows how it loads, nor moves for it, until all of them are in. A batch ends only once
-- every plugin in it has said it is done installing: pep's install is over (Installed), pep has
-- started what it installed (Done: on a first start, that comes after the whole install task),
-- and no row still says installing. Listening starts with the ui add-on, which loads this
-- file; the view only reads it.
--
-- Then, while the drawer shows, the rows turn to what they are now one at a time, in the order
-- they loaded: one that loaded goes up to the others that did, right under the last of them,
-- and one that did not stays where it is. `pace` says how long each takes: the slow end for
-- one, the quick end for twenty or more.

local M = {}

---@type table<string, true>? the batch's plugins, by name, while it runs
local names
---@type table<string, true> by name: done installing, in this batch
local finished = {}
local installed = false -- pep's install of the batch is over
---@type table<string, true> by name: loaded already when it joined the batch
local before = {}
local number = 0 -- of the batch, counted from the first

--- Which batch it is, or was while its rows still turn: a new one is followed anew.
---@return integer
function M.number()
  return number
end

--- How long each row takes to turn to how it is now, in ms: the quickest and the slowest.
M.pace = { 50, 300 }

---@type table<string, true>? by name: what still looks installed, once the batch is over
local hidden
local lead ---@type string? the one that turns next, then the one that just did: the cursor is on it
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

--- Whether `name`'s row says only that it is in: done installing in the batch that runs, or
--- in the one that is over, before its turn.
---@param name string
---@return boolean
function M.installed(name)
  return M.hidden(name) or M.has(name) and (finished[name] or installed)
end

--- Whether `name`'s row keeps its place as if it had not loaded, loaded or not: in the batch,
--- or waiting its turn after it, and not loaded already when the batch began.
---@param name string
---@return boolean
function M.waits(name)
  return (M.has(name) or M.hidden(name)) and not before[name]
end

--- How long each of `n` plugins takes to turn, in ms.
---@param n integer
---@return integer
local function step(n)
  local quick, slow = M.pace[1], M.pace[2]
  return math.floor(slow - (slow - quick) * math.min(1, math.max(0, (n - 1) / 19)) + 0.5)
end

--- Turn the batch's rows, one at a time.
---@async
---@param list string[] names, in the order they turn
local function turn(list)
  local async = require('pep.async')
  local ms = step(#list)
  lead = list[1]
  for _, name in ipairs(list) do
    async.sleep(ms)
    if not hidden then
      return
    end
    hidden[name] = nil
    lead = name
  end
  hidden, lead = nil, nil
end

--- The batch's plugins, in the order the Plugins view lists them once they show how they are:
--- what loaded, as it did, then the rest where they always are.
---@param batch table<string, true>
---@return string[]
local function in_order(batch)
  local list = {}
  for _, p in ipairs((require('pep.addons.ui.plugins').sorted(require('pep').plugins()))) do
    if batch[p.name] and p.state ~= 'failed' then
      list[#list + 1] = p.name
    end
  end
  return list
end

--- Listen to pep, for as long as the add-on is on.
---@param me pep.Me
---@param visible fun(): boolean whether the drawer shows: only then do rows turn one by one
function M.start(me, visible)
  local events = require('pep.events')
  local started = false

  --- End the batch, if every plugin in it has said it is done installing.
  local function over()
    if not (names and installed and started) then
      return
    end
    local pep = require('pep')
    for name in pairs(names) do
      local p = pep.plugin(name)
      if p and p.activity == 'installing' then
        return
      end
    end
    local batch = names
    names = nil
    -- Read with `names` gone: where each is, as it is now.
    local list = visible() and in_order(batch) or {}
    if #list == 0 then
      before = {}
      return
    end
    hidden = {}
    for _, name in ipairs(list) do
      hidden[name] = true
    end
    turning = me.task('turn', turn, list)
  end

  me.defer(events.on('Installing', function(d)
    if not names then
      finished, before, number = {}, {}, number + 1
      -- A new batch: what still turns from the last is as it is now.
      if turning and not turning:completed() then
        turning:close()
      end
      hidden, lead = nil, nil
    end
    names, installed = names or {}, false
    local pep = require('pep')
    for _, name in ipairs(d.names) do
      names[name] = true
      local p = pep.plugin(name)
      before[name] = before[name] or p and p.state == 'loaded' or nil
    end
  end))
  me.defer(events.on('Activity', function(d)
    local name = d.plugin.name
    if names and names[name] and d.from == 'installing' and d.to ~= 'installing' then
      finished[name] = true
      -- The last one to say so may come after pep's own end of the install.
      over()
    end
  end))
  me.defer(events.on('Installed', function()
    installed = true
    over()
  end))
  me.defer(events.on('Done', function()
    started = true
    over()
  end))
  me.defer(function()
    names, hidden, lead, before = nil, nil, nil, {}
  end)
end

return M
