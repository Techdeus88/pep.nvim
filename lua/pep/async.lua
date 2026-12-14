-- The one file that touches vim.async. Everything in pep that waits goes through here.
--
-- Three rules live here, so the rest of pep never has to think about them:
--
-- * Work is owned by what it is for, not by who asked first. A plugin's load, build or
--   install is a top-level task (spawn), started at once, that any number of triggers
--   await. Closing a trigger never cancels a load someone else is also waiting on.
-- * Nothing waits by blocking but block(), and only pep.load() calls it: a function you
--   call that must answer whether the plugin loaded. Everything else is fire and report:
--   setup() starts the session and returns, a trigger starts a load and replays when it
--   ends, require() takes a load that finished at once and refuses one still under way.
--   A load that never has to wait (no build, no awaiting config) finishes before the call
--   that started it returns, so most of them are ready at once anyway.
-- * vim.pack runs one call at a time, outside pep's tasks. vim.pack.add/update wait for
--   git with their own task and :wait(); called from inside a pep task that task would
--   become pep's child, and closing pep's would cancel a clone. pack() calls them from a
--   plain coroutine, so vim.pack's task stays its own, with no tick in between.
--
-- Awaits between pep tasks are recorded, so a cycle (A's config requires B, which needs A)
-- raises at once instead of deadlocking.

local async = vim.async

local M = {}

--- A debug line in pep.log (see pep.log). Looked up, not required: pep.log requires this
--- file, and it is loaded before anything here logs.
---@param scope string
---@param fmt string
---@param ... any
local function debug(scope, fmt, ...)
  local log = package.loaded['pep.log']
  if log and log.debug_on then
    log.debug(scope, fmt, ...)
  end
end

---@return boolean
local function debugging()
  local log = package.loaded['pep.log']
  return log ~= nil and log.debug_on == true
end

--- The first line of an error, for a debug line.
---@param err any
---@return string
local function first_line(err)
  return (tostring(err):match('^[^\n]*'))
end

M.sleep = async.sleep
M.timeout = async.timeout
M.iter = async.iter
M.semaphore = async.semaphore
M.wrap = async.wrap
M.checkpoint = async.checkpoint
M.is_closing = async.is_closing

--- What await() and block() raise or return when waiting would close a cycle.
M.CYCLE = 'pep: waiting here would deadlock (a cycle)'

--- How long block() waits, in ms, before it gives up: a cycle pep could not see, one
--- through a task of your own, ends here instead of holding Neovim.
M.block_timeout = 10000

---@class pep.Holder a pep task, known before vim.async has made it
---@field co? thread the task's coroutine, once it has started
---@field handle? boolean the handle future() gives out, not the work itself

-- Weak: a finished task and its coroutine go with the garbage.
---@type table<vim.async.Task, pep.Holder>
local holders = setmetatable({}, { __mode = 'k' })
---@type table<thread|table, pep.Holder> the pep task each coroutine waits on now
local waits = setmetatable({}, { __mode = 'k' })

-- LuaJIT's coroutine.running() is nil on the main thread: this stands for it.
local MAIN = {}

---@return thread|table
local function running()
  return coroutine.running() or MAIN
end

---@param holder pep.Holder
---@param fn async fun(...): ...
---@return async fun(...): ...
local function tracked(holder, fn)
  ---@async
  local function run(...)
    holder.co = coroutine.running()
    return fn(...)
  end
  return run
end

--- Whether waiting on `target` from here would wait on ourselves: follow what each task
--- waits on, from `target`, and see if the chain comes back to this coroutine.
---@param target vim.async.Task
---@return boolean
local function closes_cycle(target)
  local me = running()
  local seen = {}
  local h = holders[target]
  while h and not seen[h] do
    seen[h] = true
    if not h.co then
      return false
    end
    if h.co == me then
      return true
    end
    h = waits[h.co]
  end
  return false
end

---@param name? string
---@param fn async fun(...): ...
---@param holder? pep.Holder made beforehand, so a wait on it can be recorded first
---@param ... any
---@return vim.async.Task
local function make(name, fn, holder, ...)
  holder = holder or {}
  -- The log's own writer: logging it would start another writer, forever.
  local logged = debugging() and name ~= 'pep log'
  local label = (name or '(unnamed)') .. (holder.handle and ' [handle]' or '')
  local t0 = vim.uv.hrtime()
  if logged then
    debug('task', 'start %s', label)
  end
  local task = name and async.run(name, tracked(holder, fn), ...) or async.run(tracked(holder, fn), ...)
  holders[task] = holder
  if logged then
    task:on_complete(function(err)
      local ms = (vim.uv.hrtime() - t0) / 1e6
      if err == nil then
        debug('task', 'end %s: ok in %.1fms', label, ms)
      else
        debug('task', 'end %s: failed in %.1fms: %s', label, ms, first_line(err))
      end
    end)
  end
  return task
end

--- A top-level task, started now: owned by nobody, so closing whatever created it does
--- not close it. Created from a plain coroutine, because vim.async makes a task created
--- inside another task its child, and :detach() would only start it a tick later.
---@param name string
---@param fn async fun(...): ...
---@param ... any
---@return vim.async.Task
function M.spawn(name, fn, ...)
  return M.spawn_as(nil, name, fn, ...)
end

---@param holder? pep.Holder
---@param name string
---@param fn async fun(...): ...
---@param ... any
---@return vim.async.Task
function M.spawn_as(holder, name, fn, ...)
  local args = vim.F.pack_len(...)
  local co = coroutine.create(function()
    return make(name, fn, holder, vim.F.unpack_len(args))
  end)
  local ok, task = coroutine.resume(co)
  if not ok then
    error(task, 0)
  end
  return task
end

--- Say when `task` fails. For a task nobody awaits: its error would go nowhere, as
--- vim.async keeps the error of a task for whoever awaits it, and nobody does.
---@param task vim.async.Task
---@param what string what it was doing, for the message
---@return vim.async.Task task
function M.loud(task, what)
  task:on_complete(function(err)
    if err ~= nil and err ~= 'closed' then
      -- Maybe in a fast callback: report() from the main loop.
      vim.schedule(function()
        require('pep.events').report(('%s: %s'):format(what, tostring(err)), vim.log.levels.ERROR)
      end)
    end
  end)
  return task
end

--- A top-level task whose handle exists before `fn` starts. spawn() runs `fn` at once,
--- before it can return the handle, so a memo slot filled from its result is still empty
--- for anything `fn` calls on the way: a plugin's load that, through a config and a
--- require(), asks for that same plugin's load. `store` gets the handle first; then `fn`
--- runs, and the handle ends as `fn` does. Closing the handle does not stop `fn`.
---@param name string
---@param store fun(handle: vim.async.Task)
---@param fn async fun(...): ...
---@param ... any
---@return vim.async.Task
function M.future(name, store, fn, ...)
  local resolve, early
  local handle = M.spawn_as(
    { handle = true },
    name,
    ---@async
    function()
      local r = vim.F.pack_len(async.await(function(cb) ---@param cb fun(...: any)
        if early then
          return cb(vim.F.unpack_len(early))
        end
        resolve = cb
      end))
      if not r[1] then
        error(r[2], 0)
      end
      return unpack(r, 2, r.n)
    end
  )
  store(handle)
  -- The handle waits on the worker, for closes_cycle(): recorded before the worker runs,
  -- since a cycle can close while it is still starting.
  local worker_holder = {}
  waits[holders[handle].co] = worker_holder
  local worker = M.spawn_as(worker_holder, name, fn, ...)
  worker:on_complete(function(err, ...)
    local r = err == nil and vim.F.pack_len(true, ...) or vim.F.pack_len(false, err)
    if resolve then
      resolve(vim.F.unpack_len(r))
    else
      early = r
    end
  end)
  return handle
end

--- A task owned by the one running now: it starts at that one's next await, and is
--- closed with it. For the parts of one job, such as a load's config and after.
---@param name string
---@param fn async fun(...): ...
---@param ... any
---@return vim.async.Task
function M.child(name, fn, ...)
  return make(name, fn, nil, ...)
end

--- Await a task, or a callback-style function the way vim.async.await takes one. A task
--- pep made is checked for a cycle first, and raises M.CYCLE instead of deadlocking.
---@async
---@param ... any a task, or (fn) / (argc, fn, ...)
---@return any ...
function M.await(...)
  local t = ...
  if type(t) ~= 'table' or not holders[t] then
    return async.await(...)
  end
  if t:completed() then
    return async.await(t)
  end
  if closes_cycle(t) then
    error(M.CYCLE, 0)
  end
  local me = running()
  waits[me] = holders[t]
  local r = vim.F.pack_len(async.pawait(t))
  waits[me] = nil
  if not r[1] then
    error(r[2], 0)
  end
  return unpack(r, 2, r.n)
end

--- Protected await(): ok first, then the results or the error.
---@async
---@param ... any
---@return boolean ok, any ...
function M.pawait(...)
  local args = vim.F.pack_len(...)
  return pcall(
    ---@async
    function()
      return M.await(vim.F.unpack_len(args))
    end
  )
end

--- Whether waiting on `t` from here would wait on ourselves.
---@param t vim.async.Task
---@return boolean
function M.cycle(t)
  return closes_cycle(t)
end

---@param t vim.async.Task finished
---@return boolean ok
---@return any ...
local function results(t)
  local r
  t:on_complete(function(err, ...)
    r = err == nil and vim.F.pack_len(true, ...) or vim.F.pack_len(false, err)
  end)
  return unpack(r, 1, r.n)
end

--- A finished task's results, without waiting: ok first. Nothing for one still running.
---@param t vim.async.Task
---@return boolean? ok nil while it runs
---@return any ...
function M.result(t)
  if not t:completed() then
    return nil
  end
  return results(t)
end

--- The one blocking wait: pump the event loop until the task ends. Only pep.load() calls
--- it (tests/cases/invariants.lua holds that); everything else awaits or reports.
--- Protected: ok first.
---@param t vim.async.Task
---@param timeout? integer ms, default M.block_timeout
---@return boolean ok, any ...
function M.block(t, timeout)
  if t:completed() then
    debug('async', 'block: done already')
    return results(t)
  end
  if vim.in_fast_event() then
    debug('async', 'block: refused in a fast event')
    return false, 'cannot wait in a fast event'
  end
  if closes_cycle(t) then
    debug('async', 'block: refused, it would wait on itself')
    return false, M.CYCLE
  end
  local me = running()
  waits[me] = holders[t]
  local t0 = vim.uv.hrtime()
  debug('async', 'block: waiting, at most %dms', timeout or M.block_timeout)
  local r = vim.F.pack_len(t:pwait(timeout or M.block_timeout))
  waits[me] = nil
  local how = r[1] and 'done' or ('failed: ' .. first_line(r[2]))
  debug('async', 'block: %s after %.1fms', how, (vim.uv.hrtime() - t0) / 1e6)
  return unpack(r, 1, r.n)
end

--- Get back on the main loop, where the editor's state may be touched. Free when
--- already there: only a fast event (a libuv callback) costs a tick.
---@async
function M.main()
  if vim.in_fast_event() then
    async.await(1, vim.schedule)
  end
end

--- Let the editor run: resume on the next turn of the event loop.
---@async
function M.tick()
  async.await(1, vim.schedule)
end

-- The process groups system() runs that are still going, by their leader's pid.
---@type table<integer, true>
local groups = {}

--- Kill a process group, its leader and all it started, with SIGKILL. On Windows,
--- which has no such groups, taskkill ends the process tree.
---@param pid integer
local function kill_group(pid)
  if vim.fn.has('win32') == 1 then
    vim.fn.system({ 'taskkill', '/T', '/F', '/PID', tostring(pid) })
  else
    vim.uv.kill(-pid, 'sigkill')
  end
end

-- Quitting kills every group still running: nothing would wait for what they make.
vim.api.nvim_create_autocmd('VimLeavePre', {
  group = vim.api.nvim_create_augroup('pep.system', {}),
  callback = function()
    for pid in pairs(groups) do
      groups[pid] = nil
      kill_group(pid)
    end
  end,
})

---@class pep.SystemOpts: vim.SystemOpts
--- Run it as a process group of its own, which closing the task or quitting Neovim kills
--- whole, with SIGKILL. For builds: make starts cargo, which starts rustc, and a signal
--- to make alone leaves those running.
---@field group? boolean

--- Run a command and wait for it, back on the main loop. A command that cannot start
--- (no such program, its cwd gone) ends with code -1 and the reason as stderr, rather
--- than raising. Closing the task waiting here kills the command.
---@async
---@param cmd string[]
---@param opts? pep.SystemOpts
---@return vim.SystemCompleted
function M.system(cmd, opts)
  opts = opts or {}
  local group = opts.group
  local t0 = vim.uv.hrtime()
  debug('system', 'run %s (cwd %s%s)', table.concat(cmd, ' '), opts.cwd or '.', group and ', own process group' or '')
  if group then
    opts = vim.tbl_extend('force', opts, { detach = true })
    opts.group = nil
  end
  local r = async.await(function(done)
    ---@cast done fun(out: vim.SystemCompleted)
    local pid ---@type integer?
    local ok, obj = pcall(vim.system, cmd, opts, function(out)
      if pid then
        groups[pid] = nil
      end
      done(out)
    end)
    if not ok then
      done({ code = -1, signal = 0, stdout = '', stderr = tostring(obj) })
      return
    end
    if group then
      pid = obj.pid
      groups[pid] = true
    end
    debug('system', 'started pid %s: %s', obj.pid, cmd[1])
    return {
      close = function(_, cb)
        debug('system', 'stop pid %s: %s', obj.pid, pid and groups[pid] and 'SIGKILL to its group' or 'SIGTERM')
        if pid and groups[pid] then
          groups[pid] = nil
          kill_group(pid)
        elseif not obj:is_closing() then
          obj:kill('sigterm')
        end
        if cb then
          cb()
        end
      end,
      is_closing = function()
        return obj:is_closing()
      end,
    }
  end) --[[@as vim.SystemCompleted]]
  M.main()
  debug(
    'system',
    'exit %s: code %s, signal %s, in %.1fms%s',
    cmd[1],
    r.code,
    r.signal,
    (vim.uv.hrtime() - t0) / 1e6,
    r.code ~= 0 and ('; ' .. first_line(r.stderr or '')) or ''
  )
  return r
end

-- One vim.pack call at a time: vim.pack waits for git with vim.wait, so timers and
-- callbacks run meanwhile, and none of them may call vim.pack again until it returns.
local disk = async.semaphore(1)

--- Whether a vim.pack call is running now, or waiting its turn.
---@type integer
M.pack_busy = 0

--- Call `fn` (vim.pack.add, update, del or get), one at a time, and return what it
--- returns. From a plain coroutine: vim.async makes a task created inside a pep task that
--- task's child, and vim.pack's own task must not be one, or closing pep's would cancel a
--- clone. With the lock free nothing yields, so a call at startup costs no tick.
--- Protected: ok first.
---@async
---@param fn function
---@param ... any
---@return boolean ok, any ...
function M.pack(fn, ...)
  local args = vim.F.pack_len(...)
  local t0 = vim.uv.hrtime()
  debug('pack', 'vim.pack call: %s', M.pack_busy > 0 and 'waits for the call before it' or 'start')
  M.pack_busy = M.pack_busy + 1
  -- Closing the task while it waits its turn raises here.
  local got, err = pcall(disk.acquire, disk)
  if not got then
    M.pack_busy = M.pack_busy - 1
    return false, err
  end
  local co = coroutine.create(function()
    return pcall(fn, vim.F.unpack_len(args))
  end)
  -- resume's ok, then pcall's ok and fn's results.
  local r = vim.F.pack_len(coroutine.resume(co))
  disk:release()
  M.pack_busy = M.pack_busy - 1
  local done_ok, why = r[1] and r[2], not r[1] and r[2] or not r[2] and r[3] or nil
  debug(
    'pack',
    'vim.pack call: %s in %.1fms',
    done_ok and 'done' or ('failed: ' .. first_line(why)),
    (vim.uv.hrtime() - t0) / 1e6
  )
  if not r[1] then
    return false, r[2]
  end
  return unpack(r, 2, r.n)
end

-- Streams --------------------------------------------------------------------------

---@class pep.Stream
---@field push fun(item: any) add an item; from anywhere, a fast event too
---@field next async fun(): any wait for the next item; nil once it is closed and empty
---@field take fun(): any the next item if one is there already, else nil
---@field close fun() nothing more comes: a waiting reader gets nil

--- A queue between code that must not wait and a task that does: push() returns at once,
--- and the reader wakes on a later tick. So what reads a stream never runs inside what
--- fills it. One reader at a time. Before VimEnter no tick comes, so what is pushed while
--- init.lua runs is read right after it.
---@return pep.Stream
function M.stream()
  local items, first, last = {}, 1, 0
  local closed = false
  local wake ---@type fun()? set while the reader waits
  local s = {}

  function s.take()
    if first > last then
      return nil
    end
    local item = items[first]
    items[first] = nil
    first = first + 1
    return item
  end

  function s.push(item)
    if closed or item == nil then
      return
    end
    last = last + 1
    items[last] = item
    if wake then
      wake()
    end
  end

  function s.close()
    closed = true
    if wake then
      wake()
    end
  end

  ---@async
  function s.next()
    while first > last do
      if closed then
        return nil
      end
      async.await(function(done) ---@param done fun()
        local waiting = true
        wake = function()
          wake = nil
          vim.schedule(function()
            if waiting then
              waiting = false
              done()
            end
          end)
        end
        return {
          close = function(_, cb)
            waiting, wake = false, nil
            if cb then
              cb()
            end
          end,
          is_closing = function()
            return not waiting
          end,
        }
      end)
    end
    return s.take()
  end

  return s
end

---@type table<string, vim.async.Semaphore>
local repos = {}

--- A lock on one repo: two fetches in one repo race for its refs, and vim.pack's loses
--- quietly. A check holds it while it fetches, an update while vim.pack moves the repo.
---@param name string
---@return vim.async.Semaphore
function M.repo(name)
  repos[name] = repos[name] or async.semaphore(1)
  return repos[name]
end

--- Hold the locks of several repos, in a fixed order so two callers never deadlock, and
--- run `fn`.
---@async
---@param names string[]
---@param fn async fun(): ...
---@return any ...
function M.with_repos(names, fn)
  -- Each once: a semaphore of 1 taken twice by one holder waits on itself forever.
  local sorted, seen = {}, {}
  for _, name in ipairs(names) do
    if not seen[name] then
      seen[name] = true
      sorted[#sorted + 1] = name
    end
  end
  table.sort(sorted)
  debug('async', 'repo locks: %s', table.concat(sorted, ', '))
  local held = {}
  local r = vim.F.pack_len(pcall(
    ---@async
    function()
      for _, name in ipairs(sorted) do
        M.repo(name):acquire()
        held[#held + 1] = name
      end
      return fn()
    end
  ))
  for _, name in ipairs(held) do
    M.repo(name):release()
  end
  if not r[1] then
    error(r[2], 0)
  end
  return unpack(r, 2, r.n)
end

--- Wait for an autocmd event to fire once. Closing the waiting task removes the autocmd.
---@async
---@param event string
---@param opts? vim.api.keyset.create_autocmd
---@return vim.api.keyset.create_autocmd.callback_args
function M.event(event, opts)
  debug('async', 'wait for %s', event)
  local args = async.await(function(done)
    local id = vim.api.nvim_create_autocmd(
      event,
      vim.tbl_extend('force', opts or {}, {
        once = true,
        callback = function(args)
          done(args)
        end,
      })
    )
    return {
      close = function(_, cb)
        pcall(vim.api.nvim_del_autocmd, id)
        if cb then
          cb()
        end
      end,
    }
  end)
  debug('async', 'got %s', event)
  return args --[[@as vim.api.keyset.create_autocmd.callback_args]]
end

-- Files ----------------------------------------------------------------------------
-- libuv's own file calls, awaited: the task yields while the disk works. Each ends in a
-- fast event, so these that return to you call main() first; the raw ones do not, for
-- several calls in a row.
--
-- Until VimEnter they do not yield. No event loop turns before it (Neovim starts its
-- loop after), so a task that yields during init.lua resumes only after VimEnter and the
-- first draw: setup() would register nothing in time for init.lua, VimEnter autocmds, or
-- a session that restores options naming your plugins. The disk is read on the spot then,
-- with nothing else that could have run meanwhile. Still no Task:wait(): nothing blocks.

local uv = vim.uv

-- vim.async.await, typed for libuv's calls, whose overloads its generics cannot follow.
local uv_await = async.await --[[@as async fun(argc: integer, fn: function, ...: any): any, any]]

--- A libuv file call, as its callback would get it: err, then the result. Awaited once
--- the loop runs; before VimEnter, called on the spot.
---@async
---@param argc integer where the callback goes
---@param fn function
---@param ... any
---@return any err, any result
local function fs(argc, fn, ...)
  if vim.v.vim_did_enter == 0 and not vim.in_fast_event() then
    local res, err = fn(...)
    return err, res
  end
  return uv_await(argc, fn, ...)
end

---@async
---@param path string
---@return string? text nil when it cannot be read
local function read_raw(path)
  local _, fd = fs(4, uv.fs_open, path, 'r', 438)
  if not fd then
    return nil
  end
  local _, stat = fs(2, uv.fs_fstat, fd)
  local _, data = fs(4, uv.fs_read, fd, stat and stat.size or 0, 0)
  fs(2, uv.fs_close, fd)
  return data
end

--- Read a file. nil when it is not there or cannot be read.
---@async
---@param path string
---@return string?
function M.read(path)
  local text = read_raw(path)
  M.main()
  return text
end

--- Read several files, in order, with one trip back to the main loop.
---@async
---@param paths string[]
---@return (string|false)[] texts false for one that cannot be read
function M.read_all(paths)
  local out = {}
  for i, path in ipairs(paths) do
    out[i] = read_raw(path) or false
  end
  M.main()
  return out
end

--- Write a file whole, making its folder first.
---@async
---@param path string
---@param text string
---@return boolean ok
function M.write(path, text)
  return M.append(path, text, 'w')
end

--- Add to the end of a file, making it and its folder first.
---@async
---@param path string
---@param text string
---@param flags? string 'a', or 'w' to write it whole
---@return boolean ok
function M.append(path, text, flags)
  M.main()
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local _, fd = fs(4, uv.fs_open, path, flags or 'a', 420)
  local ok = false
  if fd then
    local err = fs(4, uv.fs_write, fd, text, -1)
    ok = err == nil
    fs(2, uv.fs_close, fd)
  end
  M.main()
  return ok
end

--- What is at `path`, or nil.
---@async
---@param path string
---@return uv.fs_stat.result?
function M.stat(path)
  local _, st = fs(2, uv.fs_stat, path)
  M.main()
  return st
end

--- The path with links resolved, or nil when it is not there.
---@async
---@param path string
---@return string?
function M.realpath(path)
  local _, real = fs(2, uv.fs_realpath, path)
  M.main()
  return real
end

--- Every file under `dir` whose name ends in `suffix`, however deep, sorted. Hidden
--- names are skipped, as a glob skips them; links are followed, 30 folders deep at most.
---@async
---@param dir string
---@param suffix string
---@return string[]
function M.files(dir, suffix)
  local out = {}
  ---@async
  local function walk(d, depth)
    local _, h = fs(2, uv.fs_scandir, d)
    while h do
      local name, kind = uv.fs_scandir_next(h)
      if not name then
        break
      end
      local path = d .. '/' .. name
      if name:sub(1, 1) ~= '.' and (kind == 'link' or kind == nil) then
        local _, st = fs(2, uv.fs_stat, path)
        kind = st and st.type
      end
      if name:sub(1, 1) == '.' then
        kind = nil
      end
      if kind == 'directory' and depth < 30 then
        walk(path, depth + 1)
      elseif kind == 'file' and name:sub(-#suffix) == suffix then
        out[#out + 1] = path
      end
    end
  end
  walk(dir, 0)
  table.sort(out)
  M.main()
  return out
end

-- Whether UIEnter has fired: pep loads during init.lua, before it can.
local ui_entered = false
vim.api.nvim_create_autocmd('UIEnter', {
  once = true,
  callback = function()
    ui_entered = true
  end,
})

--- Wait until startup is over: until the UI is up when one is coming, else until VimEnter.
--- Returns at once when that has happened already, as it may have by the time a task
--- that read files on the way gets here.
---@async
---@param ui boolean whether a UI is coming
function M.entered(ui)
  debug('async', 'entered: until %s', ui and 'UIEnter' or 'VimEnter')
  if ui then
    if not ui_entered and not (vim.v.vim_did_enter == 1 and #vim.api.nvim_list_uis() > 0) then
      M.event('UIEnter')
    end
  elseif vim.v.vim_did_enter == 0 then
    M.event('VimEnter')
  end
end

---@type table<table, function> the `done` of each callback() under way
local waited = {} -- luacheck: ignore 241

--- Call a callback-style function that ends by calling `done(...)`, and wait for it:
--- a build's `function(p, done)`, or a yes or no someone asks their own way.
---@async
---@param fn fun(done: fun(...))
---@return any ...
function M.callback(fn)
  local key = {}
  local r = vim.F.pack_len(pcall(async.await, function(done) ---@param done fun(...: any)
    -- One nobody keeps would be collected, and end the wait at a moment of Lua's choosing:
    -- a build that never calls it is to hit its timeout.
    waited[key] = done
    local called = false
    fn(function(...)
      if not called then
        called = true
        done(...)
      end
    end)
  end))
  waited[key] = nil
  if not r[1] then
    error(r[2], 0)
  end
  return unpack(r, 2, r.n)
end

---@class pep.RetryOpts
---@field again fun(...: any): boolean whether what `fn` returned is a failure worth another try
---@field tries? integer at most, the first one included; default 3
---@field delay? integer ms before the second try, doubled before each one after; default 1000

--- Run `fn` again while it fails in a way that may pass: for work a flaky network can
--- fail, such as a fetch. `opts.again` reads what `fn` returned and says whether to try
--- again. An error `fn` raises is never retried, so closing the task stops it at once,
--- in a try or in the wait between two.
---@async
---@param opts pep.RetryOpts
---@param fn async fun(): ...
---@return any ... what the last try returned
function M.retry(opts, fn)
  local tries, delay = opts.tries or 3, opts.delay or 1000
  local r
  for i = 1, tries do
    r = vim.F.pack_len(fn())
    if i == tries or not opts.again(vim.F.unpack_len(r)) then
      break
    end
    debug('async', 'retry: try %d of %d failed, again in %dms', i, tries, delay * 2 ^ (i - 1))
    async.sleep(delay * 2 ^ (i - 1))
  end
  return vim.F.unpack_len(r)
end

return M
