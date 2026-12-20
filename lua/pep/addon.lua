-- Add-ons: parts of pep you can leave out, or put your own in place of. pep installs,
-- builds, loads, checks and updates plugins without any of them.
--
-- An add-on is one async function, `fn(me, opts)`, and while it is on, that is one
-- running task. Everything it sets up, it sets up through `me`; when the task ends,
-- because it was turned off or because it failed, all of that is undone. Returning does
-- not end it: one that only offers functions stays on until it is turned off.
--
-- Two rules keep pep whole without them. Nothing in pep names an add-on, except the list
-- of those on by default (default_opts.addons). And pep never waits for one: events reach
-- it through a queue it reads on a later tick, and what it answers pep can do itself.

local async = require('pep.async')
local events = require('pep.events')
local log = require('pep.log')

local M = {}

-- Where `true`, or options with no `use`, find an add-on: one of pep's own.
local home = 'pep.addons.'

-- What was an add-on once and is part of pep now: options that still name it say so,
-- rather than fail, or seem to turn it off.
---@type table<string, string>
local in_core = { updates = 'update checks are' }

---@alias pep.AddonFn async fun(me: pep.Me, opts: table)
---@alias pep.AddonValue boolean|string|pep.AddonFn|table a module, a function, or options, with yours as `use`

---@class pep.Command a subcommand of :Pep
---@field run fun(args: string[], bang: boolean)
---@field complete? fun(): string[] what its arguments may be

---@class pep.Running
---@field name string
---@field undo fun()[] last first when it ends
---@field tasks table<vim.async.Task, true>
---@field task? vim.async.Task
---@field ended? boolean

---@type table<string, pep.Running> the add-ons that are on, by name
M.running = {}

--- Subcommands of :Pep that add-ons brought, by name; '' is the bare :Pep. Each wins over
--- one of pep's own with that name.
---@type table<string, pep.Command>
M.commands = {}

---@param a pep.Running
---@param msg string
---@param err any
local function failed(a, msg, err)
  events.report(('add-on `%s` %s: %s'):format(a.name, msg, tostring(err)), vim.log.levels.ERROR)
end

--- Undo what an add-on set up, and stop what it started.
---@param a pep.Running
local function undo(a)
  if a.ended then
    return
  end
  a.ended = true
  if M.running[a.name] == a then
    M.running[a.name] = nil
  end
  for i = #a.undo, 1, -1 do
    local ok, err = pcall(a.undo[i])
    if not ok then
      failed(a, 'failed to clean up', err)
    end
  end
  for task in pairs(a.tasks) do
    task:close()
  end
  log.debug('addon', '%s: off', a.name)
end

--- What an add-on gets: each call is undone when the add-on ends.
---@param a pep.Running
---@return pep.Me
local function handle(a)
  ---@class pep.Me
  ---@field name string
  local me = { name = a.name }

  --- Nothing may be set up once the add-on has ended: nothing would undo it.
  local function alive()
    if a.ended then
      error(('add-on `%s` is off'):format(a.name), 3)
    end
  end

  ---@param fn fun()
  local function later(fn)
    a.undo[#a.undo + 1] = fn
  end

  --- Your own cleanup: a window to close, an autocmd to delete.
  ---@param fn fun()
  function me.defer(fn)
    alive()
    later(fn)
  end

  --- Events, as they come: `for name, data in me.events('Load', 'LoadError') do`. It
  --- listens from this call on, waits in between, and never misses one.
  ---@param ... string
  ---@return async fun(): string?, table?
  function me.events(...)
    alive()
    local s = events.stream({ ... })
    later(s.close)
    ---@async
    return function()
      local item = s.next()
      if item then
        return item[1], item[2]
      end
    end
  end

  --- Answer something pep hands out: see events.answer().
  ---@param name 'Ask'|'Report'|'Said'
  ---@param fn function
  function me.answer(name, fn)
    alive()
    later(events.answer(name, fn))
  end

  --- Add `require('pep').<name>`, a function or a table of them. For others to find, add-ons included: they call it if
  --- it is there, and never require() you.
  ---@param name string
  ---@param fn function|table<string, function>
  function me.offer(name, fn)
    alive()
    local pep = require('pep') --[[@as table<string, any>]]
    if pep[name] ~= nil then
      error(('`pep.%s` is there already'):format(name), 2)
    end
    later(function()
      if pep[name] == fn then
        pep[name] = nil
      end
    end)
    pep[name] = fn
  end

  --- Add a subcommand of :Pep, or take over one of pep's own.
  ---@param name string
  ---@param def pep.Command
  function me.command(name, def)
    alive()
    if M.commands[name] then
      error(('`:Pep %s` comes from another add-on'):format(name), 2)
    end
    later(function()
      M.commands[name] = nil
    end)
    M.commands[name] = def
  end

  --- Work beside the add-on's own: an error in it is reported, and ends only it.
  ---@param name string
  ---@param fn async fun(...): ...
  ---@param ... any
  ---@return vim.async.Task
  function me.task(name, fn, ...)
    alive()
    local task = async.spawn(('pep %s: %s'):format(a.name, name), fn, ...)
    a.tasks[task] = true
    task:on_complete(function(err)
      a.tasks[task] = nil
      if err ~= nil and err ~= 'closed' and not a.ended then
        failed(a, ('failed in %s'):format(name), err)
      end
    end)
    return task
  end

  return me
end

--- The function and options a value in `addons` stands for.
---@param name string
---@param value pep.AddonValue
---@return pep.AddonFn? fn, table opts, string? err
local function resolve(name, value)
  local use, opts = value, {}
  if type(value) == 'table' then
    opts = vim.tbl_extend('force', {}, value)
    use, opts.use = opts.use, nil
  end
  if use == nil or use == true then
    use = home .. name
  end
  if type(use) == 'string' then
    local ok, mod = pcall(require, use)
    if not ok then
      local missing = tostring(mod):find(("module '%s' not found"):format(use), 1, true)
      return nil, opts, missing and ('there is no module `%s`'):format(use) or tostring(mod)
    end
    use = mod
  end
  if type(use) ~= 'function' then
    return nil, opts, ('it is a %s, not a function'):format(type(use))
  end
  return use, opts
end

--- Turn an add-on off. What it set up is gone when this returns.
---@param name string
---@return boolean was_on
function M.stop(name)
  local a = M.running[name]
  if not a then
    return false
  end
  undo(a)
  if a.task and not a.task:completed() then
    a.task:close()
  end
  return true
end

--- Turn an add-on on, off (false), or on again with other options or another function.
---@param name string
---@param value pep.AddonValue
---@return boolean on
function M.set(name, value)
  if in_core[name] then
    local msg = '`%s` is no add-on any more: %s part of pep, and always on. Take it out of `addons`'
    events.report(msg:format(name, in_core[name]), vim.log.levels.WARN)
    return false
  end
  M.stop(name)
  if value == false then
    return false
  end
  local a = { name = name, undo = {}, tasks = {} } ---@type pep.Running
  local fn, opts, err = resolve(name, value)
  if not fn then
    failed(a, 'does not load', err)
    return false
  end
  log.debug('addon', '%s: on, with %s', name, opts)
  M.running[name] = a
  a.task = async.spawn(
    'pep addon ' .. name,
    ---@async
    function()
      fn(handle(a), opts)
      -- Nothing is ever pushed: this waits until the add-on is turned off.
      async.stream().next()
    end
  )
  if a.ended and not a.task:completed() then
    -- It turned itself off on the way.
    a.task:close()
  end
  a.task:on_complete(function(why)
    if not a.ended then
      undo(a)
      failed(a, 'failed, and is off', why)
    end
  end)
  return not a.ended
end

--- Turn on those setup() was given, by name.
---@param addons table<string, pep.AddonValue>
function M.start(addons)
  -- Names in order; a list entry among them is not a name, and cannot be sorted with one.
  local names = vim.tbl_filter(function(k)
    return type(k) == 'string'
  end, vim.tbl_keys(addons))
  table.sort(names)
  for _, name in ipairs(names) do
    M.set(name, addons[name])
  end
  for name, value in pairs(addons) do
    if type(name) ~= 'string' then
      events.report(
        ('setup(): `addons` takes names: addons = { name = %s }'):format(vim.inspect(value)),
        vim.log.levels.WARN
      )
    end
  end
end

return M
