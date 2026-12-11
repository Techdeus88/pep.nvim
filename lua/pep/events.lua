-- Event bus. Core modules announce what happened; features and user code listen.
-- Subscribers run in priority order and may change the payload. An event that
-- allows it is cancelled by setting `data.cancel = true`.

local M = {}
local logs = require('pep.log')

---@class pep.Sub
---@field fn fun(data: table, name: string)
---@field priority integer lower runs first
---@field once? boolean
---@field dead? boolean unsubscribed; skipped by a dispatch already walking its list
---@field off? fun() set right after the record is made

-- Every event pep emits, with its payload. Subscribing to a name not listed
-- here warns, so a typo never fails silently. Features add theirs with `define()`.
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
  Checked = true, -- { names, failed, ms, updates }     and ended; failed lists fetches that failed
  Updating = true, -- { names }                         vim.pack.update applies updates, without review
  Updated = true, -- { names, updated, failed, total, ms, restart }   and ended
  Deleting = true, -- { names }                         vim.pack.del starts
  Deleted = true, -- { names, deleted, failed, ms }      and ended
  Progress = true, -- { title, done?, total?, name?, status, percent?, build? }
  --                                                    vim.pack's progress, a check's or a build's
  Report = true, -- { msg, level, plugin?, source?, shown? }    pep has something to tell the user; plugin: the name
  --                                                    it is about. A subscriber that shows it sets handled = true
  Ask = true, -- { verb, names, done }                  a yes or no about plugins; set handled = true and
  --                                                    call done(yes) to ask it your own way
}

-- Mirrored as `User pep<Name>` for config code that prefers autocmds.
-- Disk events stay off this list: PackChanged already carries more.
M.public = { Load = true, LoadError = true, Later = true, Done = true, Updates = true, Message = true }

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

--- Declare an event a feature emits.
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

-- Events too frequent for a debug line each.
local quiet_events = { Progress = true, BuildOutput = true, Report = true, Message = true }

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
  -- Not for a debug line: the log keeps those, and one per step would run this for each.
  if M.public[name] and not (name == 'Message' and data.level == vim.log.levels.DEBUG) then
    local p = data.plugin
    vim.api.nvim_exec_autocmds('User', {
      pattern = 'pep' .. name,
      modeline = false,
      data = {
        name = p and (type(p) == 'table' and p.name or p),
        reason = data.reason,
        err = data.err and tostring(data.err),
        -- Updates: how many are pending.
        count = data.results and vim.tbl_count(data.results),
        -- Message: what was logged.
        msg = data.msg,
        level = data.level,
        source = data.source,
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

--- Tell the user something. The message feature takes this over by subscribing
--- to Report; with no subscriber it falls back to vim.notify.
---@param msg string
---@param level? integer vim.log.levels, default INFO
---@param plugin? string the plugin it is about
function M.report(msg, level, plugin)
  level = level or vim.log.levels.INFO
  local list = subs.Report
  if list and #list > 0 then
    M.emit('Report', { msg = msg, level = level, plugin = plugin })
  else
    vim.notify('pep: ' .. msg, level)
  end
  local names = { [0] = 'TRACE', 'DEBUG', 'INFO', 'WARN', 'ERROR' }
  logs.log(('[%s]'):format(names[level] or level), plugin and ('`%s`'):format(plugin) or '', msg)
end

return M
