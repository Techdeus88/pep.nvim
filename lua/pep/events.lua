-- Event bus. Core modules announce what happened; add-ons and user code listen.
-- Subscribers run in priority order and may change the payload. An event that
-- allows it is cancelled by setting `data.cancel = true`.
--
-- Three ways to take part:
--   on()      a function, run inside the emit: it may change the payload, and must be quick
--   stream()  a task reads the events in order, on a later tick, and never holds pep up
--   answer()  take over one thing pep hands out: a question, a report, what vim.pack says.
--             One at a time. While nobody answers, or the answer fails, pep does it itself.

local M = {}
local async = require('pep.async')
local logs = require('pep.log')

---@class pep.Sub
---@field fn fun(data: table, name: string)
---@field priority integer lower runs first
---@field once? boolean
---@field dead? boolean unsubscribed; skipped by a dispatch already walking its list
---@field off? fun() set right after the record is made

-- Every event pep emits, with its payload. Subscribing to a name not listed
-- here warns, so a typo never fails silently. An add-on adds its own with `define()`;
-- those that come from pep's own add-ons are here too, so listening never depends on one.
---@type table<string, true>
M.names = {
  Collect = true, -- { value, origin, root? }           what a spec file, inline root or add() gave, before it is
  --                                                    split into specs; set value to replace it. root: the
  --                                                    spec root of a file, nil for inline specs and add()
  Collected = true, -- { entries, origin }              every spec one read found, before any registers;
  --                                                    entries may be changed, added or removed
  Register = true, -- { plugin }                        a spec became a plugin record
  State = true, -- { plugin, from, to, reason }         every state change
  Activity = true, -- { plugin, from, to }              disk work on a plugin started or ended
  LoadWait = true, -- { plugin, reason, build }          waits for a build to end: its own or a dep's
  LoadPre = true, -- { plugin, reason }                 set cancel = true and cancel_reason to stop it
  Load = true, -- { plugin, reason, ms }                ms = { packadd, config }
  Step = true, -- { plugin, name, start, ms, ok }       one part of a load: init, packadd, opts, config, after;
  --                                                    start is its hrtime()
  LoadError = true, -- { plugin, reason, err }
  PackPre = true, -- { kind, name, plugin?, spec, path } from PackChangedPre, after state is updated
  Pack = true, -- { kind, name, plugin?, spec, path }   from PackChanged, after state is updated
  PackOpPre = true, -- { op, names }                    before pep calls vim.pack.<op>
  PackOp = true, -- { op, names, ok, ms, err? }         after it returns
  Build = true, -- { plugin, ok, ms, err?, output? }
  BuildOutput = true, -- { plugin, lines }               new output from a running shell build
  Phase = true, -- { name, ms, start }                  a startup step finished; start is its hrtime()
  Later = true, -- {}                                   the later queue is drained
  Done = true, -- {}                                    setup() is done: specs read, now plugins loaded;
  --                                                    with plugins missing, after their install on UIEnter
  Run = true, -- { when, where, ok, ms, err? }         one of your pep.now/later functions ran
  Time = true, -- { name, start, ms, ok, err? }         a function wrapped with pep.time() returned;
  --                                                    start is its hrtime()
  Installing = true, -- { names }                       a batch of installs starts
  Installed = true, -- { names, failed, ms }            and ended; failed lists names not on disk
  Checking = true, -- { names }                         an update check starts
  Checked = true, -- { names, failed, ms, updates, offline? }   and ended; failed lists fetches that failed.
  --                                                    offline: nothing was fetched, and no Checking came first;
  --                                                    names is empty when it was closed, or failed
  Updating = true, -- { names }                         vim.pack.update applies updates, without review
  Updated = true, -- { names, updated, failed, total, ms, restart }   and ended
  Deleting = true, -- { names }                         vim.pack.del starts
  Deleted = true, -- { names, deleted, failed, ms }      and ended
  Progress = true, -- { title, done?, total?, name?, status }  installs, batches of updates or a check
  Synced = true, -- {}                                  :Pep sync installed what was missing, and cleaned
  Report = true, -- { msg, level, plugin?, source?, shown? }    pep has something to tell the user; plugin: the name
  --                                                    it is about. A subscriber that shows it sets handled = true
  Message = true, -- pep.Message                        the messages add-on kept a message
  Debug = true, -- {}                                   with debug on, new debug lines: pep.log.debug_lines();
  --                                                    one a burst, only while something listens
  Answer = true, -- { name, on }                        someone answers `name` from now on, or no longer
}

-- What pep hands out to whoever answers it.
---@type table<string, true>
M.answerable = {
  Ask = true, -- { verb, names, question?, footer? }    a yes or no about plugins: return it, when you have it.
  --                                                    footer: it is about pep itself, which has no row
  Report = true, -- the event's payload                 show it. handled or shown: someone did, it is only to log
  Said = true, -- pep.Said                              something vim.pack was about to print (disk.lua)
}

-- Mirrored as `User pep<Name>` for config code that prefers autocmds.
-- Disk events stay off this list: PackChanged already carries more.
M.public = { Load = true, LoadError = true, Later = true, Done = true }

---@type table<string, pep.Sub[]>
local subs = {}

--- Functions that catch an error and raise it again: pep.time()'s wrappers.
---@type table<function, true>
M.rethrows = setmetatable({}, { __mode = 'k' })

-- The traceback of the last error a wrapper caught, taken where it was raised:
-- raising it again loses the stack below the wrapper.
---@type { err: any, trace: any }?
local kept

--- Whether the error an xpcall handler handles was raised again by a wrapper. Called
--- straight from the handler: level 2 is the handler, 3 `error` or the function that
--- failed, 4 the one that called `error`.
---@return boolean
local function rethrown()
  for level = 3, 4 do
    local info = debug.getinfo(level, 'f')
    if info and M.rethrows[info.func] then
      return true
    end
  end
  return false
end

--- A wrapper's xpcall handler: keeps the traceback where the error began, unless a
--- deeper wrapper already raised it again, then hands the error on unchanged.
---@param err any
---@return any
function M.keep_trace(err)
  if not (kept and kept.err == err and rethrown()) then
    kept = { err = err, trace = debug.traceback(err, 2) }
  end
  return err
end

--- An xpcall handler: debug.traceback, from where the error began even when a
--- pep.time() wrapper raised it again.
---@param err any
---@return any
function M.traceback(err)
  if kept and kept.err == err and rethrown() then
    local trace = kept.trace
    kept = nil
    return trace
  end
  return debug.traceback(err, 2)
end

--- Declare an event an add-on emits.
---@param name string
function M.define(name)
  M.names[name] = true
end

--- Subscribe to an event, or '*' for every event.
---@param name string
---@param fn fun(data: table, name: string)
---@param opts? { priority?: integer, once?: boolean } priority: lower runs first, default 50
---@return fun() unsubscribe
function M.on(name, fn, opts)
  if name ~= '*' and not M.names[name] then
    M.report(('unknown event `%s`'):format(name), vim.log.levels.WARN)
  end
  opts = opts or {}
  local sub = { fn = fn, priority = opts.priority or 50, once = opts.once } --[[@as pep.Sub]]
  -- Lists are replaced, never changed in place, so a dispatch in progress can
  -- walk its list without copying it first.
  sub.off = function()
    sub.dead = true
    subs[name] = vim.tbl_filter(function(s)
      return s ~= sub
    end, subs[name] or {})
  end
  local list = vim.list_slice(subs[name] or {})
  -- Stable insert: equal priorities keep registration order.
  local i = #list + 1
  while i > 1 and list[i - 1].priority > sub.priority do
    i = i - 1
  end
  table.insert(list, i, sub)
  subs[name] = list
  return sub.off
end

-- Events too frequent for a debug line each; Debug tells of debug lines, so it never has one.
local quiet_events = { Progress = true, BuildOutput = true, Report = true, Message = true, Debug = true }

---@param list? pep.Sub[]
---@param name string
---@param data table
local function dispatch(list, name, data)
  if not list then
    return
  end
  for _, sub in ipairs(list) do
    if not sub.dead then
      if sub.once then
        sub.off()
      end
      local ok, err = xpcall(sub.fn, M.traceback, data, name)
      if not ok then
        local msg = ('%s handler failed:\n%s'):format(name, err)
        -- A failing Report handler must not report through itself.
        if name == 'Report' then
          vim.notify('pep: ' .. msg, vim.log.levels.ERROR)
        else
          M.report(msg, vim.log.levels.ERROR)
        end
      end
    end
  end
end

--- Run the subscribers of `name`, then the '*' ones.
---@param name string
---@param data? table
---@return table data the payload, as the subscribers left it
function M.emit(name, data)
  data = data or {}
  -- Not the noisy ones: each percent of a clone, each line of a build's output; and not
  -- Report, which the log has already.
  if not quiet_events[name] and logs.debug_on then
    local p = data.plugin
    logs.debug(
      'event',
      '%s%s%s',
      name,
      p and (' ' .. (type(p) == 'table' and p.name or tostring(p))) or '',
      data.reason and (' (' .. tostring(data.reason) .. ')') or ''
    )
  end
  dispatch(subs[name], name, data)
  dispatch(subs['*'], name, data)
  if M.public[name] then
    local p = data.plugin
    vim.api.nvim_exec_autocmds('User', {
      pattern = 'pep' .. name,
      modeline = false,
      data = {
        name = p and (type(p) == 'table' and p.name or p),
        reason = data.reason,
        err = data.err and tostring(data.err),
      },
    })
  end
  return data
end

--- Whether anything listens to `name`. Emitters check this before building a payload.
---@param name string
---@return boolean
function M.has(name)
  local a, b = subs[name], subs['*']
  return (a ~= nil and #a > 0) or (b ~= nil and #b > 0)
end

--- Events, for a task to read in order: `next()` gives { name, data, time, ms }, time and ms
--- from when it was sent: os.time() and pep.log's ms(). The payload is the
--- one the subscribers had; by the time it is read, what it points at may have moved on.
---@param names string[]
---@return pep.Stream stream close() ends the subscription too
function M.stream(names)
  local s = async.stream()
  local offs = {}
  for _, name in ipairs(names) do
    offs[#offs + 1] = M.on(name, function(data, event)
      s.push({ event, data, os.time(), logs.ms() })
    end)
  end
  local close = s.close
  s.close = function()
    for _, off in ipairs(offs) do
      off()
    end
    offs = {}
    close()
  end
  return s
end

-- Answers -------------------------------------------------------------------

---@class pep.Answer
---@field fn function
---@field open table<vim.async.Task, true> the questions it is still thinking about

---@type table<string, pep.Answer>
local answers = {}

--- Answer `name`, one of M.answerable, from now on. `fn` gets the payload. For `Ask` it
--- may await, and returns the answer. For `Report` and `Said` it runs inside pep's call,
--- so it must not wait: queue the payload and return; false leaves it to pep.
---@param name string
---@param fn function
---@return fun() release
function M.answer(name, fn)
  if not M.answerable[name] then
    error(('pep hands out no `%s`'):format(tostring(name)), 2)
  elseif answers[name] then
    error(('`%s` is answered already'):format(name), 2)
  end
  local a = { fn = fn, open = {} }
  answers[name] = a
  logs.debug('event', 'answer %s: taken', name)
  M.emit('Answer', { name = name, on = true })
  return function()
    if answers[name] ~= a then
      return
    end
    answers[name] = nil
    logs.debug('event', 'answer %s: released', name)
    -- What it had not answered yet goes back to pep.
    for task in pairs(a.open) do
      task:close()
    end
    M.emit('Answer', { name = name, on = false })
  end
end

---@param name string
---@return boolean
function M.answered(name)
  return answers[name] ~= nil
end

---@param name string
---@param err any
local function answer_failed(name, err)
  local msg = ('answering %s failed: %s'):format(name, tostring(err))
  logs.log('ERROR', 'pep', msg)
  vim.notify('pep: ' .. msg, vim.log.levels.ERROR)
end

--- Put a question to whoever answers `name`, and wait for the answer. Nil when nobody
--- does, it failed, or it stopped before it had one: ask it yourself then.
---@async
---@param name string
---@param data table
---@return any answer
function M.ask(name, data)
  local a = answers[name]
  if not a then
    return nil
  end
  local task = async.spawn('pep answer ' .. name, a.fn, data)
  a.open[task] = true
  local ok, res = async.pawait(task)
  a.open[task] = nil
  if ok then
    return res
  end
  -- Closed from here: whoever asked is closing, and nobody wants the answer.
  if not task:completed() then
    task:close()
  elseif answers[name] == a then
    answer_failed(name, res)
  end
  return nil
end

--- Hand something to whoever answers `name`, without waiting.
---@param name string
---@param data table
---@return boolean taken
function M.hand(name, data)
  local a = answers[name]
  if not a then
    return false
  end
  local ok, res = pcall(a.fn, data)
  if not ok then
    answer_failed(name, res)
    return false
  end
  return res ~= false
end

---@type table<fun(): boolean, true>
local screens = {}

--- While `on()` is true, something on screen shows what pep does as it happens: pep then
--- prints nothing beside it, and neither does vim.pack. All of it is still told and logged.
---@param on fun(): boolean
---@return fun() release
function M.screen(on)
  screens[on] = true
  return function()
    screens[on] = nil
  end
end

--- Whether there is anything that may show it, now or later.
---@return boolean
function M.has_screen()
  return next(screens) ~= nil
end

--- Whether something shows what pep does now.
---@return boolean
function M.on_screen()
  for on in pairs(screens) do
    if on() then
      return true
    end
  end
  return false
end

--- Tell the user something. Something on screen that follows pep shows it (M.screen), or a
--- subscriber to Report does, setting `handled`; else whoever answers Report; else vim.notify.
---@param msg string
---@param level? integer vim.log.levels, default INFO
---@param plugin? string the plugin it is about
---@param more? { source?: string, shown?: boolean } shown: the user has seen it, this is only to log
function M.report(msg, level, plugin, more)
  level = level or vim.log.levels.INFO
  local d = { msg = msg, level = level, plugin = plugin }
  for k, v in pairs(more or {}) do
    d[k] = v
  end
  d.shown = d.shown or M.on_screen() or nil
  if M.has('Report') then
    M.emit('Report', d)
  end
  if not M.hand('Report', d) and not d.handled and not d.shown then
    vim.notify('pep: ' .. msg, level)
  end
  local names = { [0] = 'TRACE', 'DEBUG', 'INFO', 'WARN', 'ERROR' }
  logs.log(names[level] or tostring(level), plugin or 'pep', msg)
end

return M
