-- Builds: a plugin's `build`, after it installs or updates. Each one is the plugin's own
-- task (p.task.build), so waiting for a build is awaiting it: the loader of a plugin that
-- needs what a build makes awaits it, and nothing polls or keeps lists of callbacks.
--
-- A build is one of:
--   'make'        a shell command, from the plugin's folder, its output streamed
--   ':Cmd'        an Ex command the plugin defines, once it can load
--   function(p)   Lua, in a task: it may await whatever it likes
--   function(p, done)  the callback form, ended by done(ok?, msg?) or the timeout
--   { ... }       a list of those, run in order; the first that fails ends it
--
-- Two run at once (M.at_once); the rest wait their turn. A shell build is a process group
-- of its own, which quitting kills whole: the build reruns at the next start.

local async = require('pep.async')
local events = require('pep.events')
local state = require('pep.state')
local log = require('pep.log')

local api, uv = vim.api, vim.uv

local M = {}

--- How long a build in the callback form may take to call done(), in ms.
M.timeout = 300000

--- How many builds run at once. A compiler takes every core, so more of them together
--- only slows each one down, and the editor and its language servers with them.
M.at_once = 2

---@type vim.async.Semaphore?
local slots

--- Run `fn` in one of the M.at_once build slots, once one is free.
---@async
---@generic R
---@param who string the plugin, for the log
---@param fn async fun(...): R
---@return R
local function in_slot(who, fn, ...)
  slots = slots or async.semaphore(M.at_once)
  local args = vim.F.pack_len(...)
  log.debug('build', '%s: waits for one of %d build slots', who, M.at_once)
  return slots:with(
    ---@async
    function()
      log.debug('build', '%s: has a slot', who)
      return fn(vim.F.unpack_len(args))
    end
  )
end

-- Lines of build output kept on the plugin.
local log_max = 100

--- Paths function builds put on the runtimepath, and how many running builds use each.
--- The loader packadds a plugin here properly: it is not on the runtimepath for good.
---@type table<string, integer>
M.borrowed = {}

-- Written when a build starts and removed when it ends, so a build cut off by quitting
-- runs again on the next startup.
---@param p pep.Plugin
---@return string
local function marker(p)
  return vim.fs.joinpath(p.path, '.git', 'pep-build')
end

--- Whether the plugin's build is running now.
---@param p pep.Plugin
---@return boolean
function M.running(p)
  local t = p.task and p.task.build
  return t ~= nil and not t:completed()
end

--- Whether the plugin's last build was cut off by quitting.
---@param p pep.Plugin
---@return boolean
function M.interrupted(p)
  return p.path ~= nil and not M.running(p) and uv.fs_stat(marker(p)) ~= nil
end

--- New lines of a build's output onto `p.build_log`, without terminal colors.
---@param p pep.Plugin
---@param lines string[]
local function add_output(p, lines)
  local kept = p.build_log or {}
  for _, line in ipairs(lines) do
    kept[#kept + 1] = line
  end
  while #kept > log_max do
    table.remove(kept, 1)
  end
  p.build_log = kept
  if events.has('BuildOutput') then
    events.emit('BuildOutput', { plugin = p, lines = lines })
  end
end

--- A vim.system stream reader: collects the whole text in `raw` and passes each complete
--- line on as it arrives. A carriage return ends a line too, so a counter shows as it moves.
---@param p pep.Plugin
---@param raw string[]
---@return fun(err?: string, data?: string)
local function reader(p, raw)
  local partial = ''
  return function(_, data)
    raw[#raw + 1] = data
    local parts = vim.split(partial .. (data or ''), '[\r\n]')
    partial = data and table.remove(parts) or ''
    local lines = {}
    for _, part in ipairs(parts) do
      local line = vim.trim((part:gsub('\27%[[%d;?]*%a', '')))
      if line ~= '' then
        lines[#lines + 1] = line
      end
    end
    if #lines > 0 then
      vim.schedule(function()
        add_output(p, lines)
      end)
    end
  end
end

--- A shell command, from the plugin's folder: sh on Unix, so a build runs the same
--- whatever your 'shell' is; on Windows your 'shell', its flags split into words. It runs
--- as a process group of its own, so quitting kills all it started: make, cargo, rustc.
---@async
---@param p pep.Plugin
---@param cmd string
---@return string? err, string output
local function shell_build(p, cmd)
  local out, errs = {}, {}
  local argv = vim.fn.has('win32') == 1
      and vim.list_extend({ vim.o.shell }, vim.split(vim.o.shellcmdflag, ' ', { trimempty = true }))
    or { 'sh', '-c' }
  argv[#argv + 1] = cmd
  log.debug('build', '%s: shell build `%s` in %s', p.name, cmd, p.path)
  local r = async.system(argv, {
    cwd = p.path,
    text = true,
    group = true,
    stdout = reader(p, out),
    stderr = reader(p, errs),
  })
  local stderr = vim.trim(table.concat(errs))
  local output = vim.trim(table.concat(out) .. table.concat(errs))
  if r.code == -1 and #out == 0 and #errs == 0 then
    -- It never started: no sh, or the plugin's folder is gone.
    return vim.split(r.stderr or 'could not start', '\n')[1], ''
  end
  -- A build killed by a signal (the OOM killer, a crash) exits with code 0 and a signal.
  if r.code ~= 0 or (r.signal or 0) ~= 0 then
    return stderr ~= '' and stderr or r.code ~= 0 and ('exit ' .. r.code) or ('killed by signal ' .. r.signal), output
  end
  return nil, output
end

--- Put the plugin and its dependencies, however deep, on the runtimepath for a build:
--- blink.cmp's build requires blink.lib, say. Those already there for good are left be.
---@param p pep.Plugin
---@return pep.Plugin[] borrowed
local function borrow(p)
  local rtp = vim.opt.rtp:get() --[[@as string[] ]]
  local res, seen = {}, {}
  local function walk(q)
    if seen[q] or not q.path then
      return
    end
    seen[q] = true
    local n = M.borrowed[q.path]
    if n or not vim.list_contains(rtp, q.path) then
      if not n then
        vim.opt.rtp:prepend(q.path)
      end
      M.borrowed[q.path] = (n or 0) + 1
      res[#res + 1] = q
    end
    for _, name in ipairs(q.deps or {}) do
      local d = state.plugins[name]
      if d then
        walk(d)
      end
    end
  end
  walk(p)
  return res
end

--- Take what a function build borrowed off the runtimepath again, but not a plugin that
--- loaded meanwhile or that another running build still uses; forget the modules the
--- build loaded from them, so a later require() loads the plugin properly.
---@param borrowed pep.Plugin[]
---@param before table<string, true> modules loaded before the build
local function restore(borrowed, before)
  local gone = {}
  for _, q in ipairs(borrowed) do
    local n = M.borrowed[q.path] - 1
    M.borrowed[q.path] = n > 0 and n or nil
    if n == 0 and q.state ~= 'loaded' then
      vim.opt.rtp:remove(q.path)
      gone[#gone + 1] = vim.fs.joinpath(q.path, 'lua')
    end
  end
  if #gone == 0 then
    return
  end
  -- vim.loader searches its cached runtimepath first and re-reads it only after a miss;
  -- without one it would keep finding these plugins' modules.
  vim.loader.find(' pep: refresh the runtimepath cache ')
  for mod in pairs(package.loaded) do
    if not before[mod] then
      local rel = mod:gsub('%.', '/')
      for _, lua in ipairs(gone) do
        local file = vim.fs.joinpath(lua, rel)
        if uv.fs_stat(file .. '.lua') or uv.fs_stat(file .. '/init.lua') then
          package.loaded[mod] = nil
          break
        end
      end
    end
  end
end

--- A Lua function. It sees the plugin and its dependencies on the runtimepath, so their
--- modules and autoload functions resolve, but the plugin is not loaded: no plugin/
--- files, no config, and a plugin that waits for a trigger keeps waiting.
---@async
---@param p pep.Plugin
---@param fn function
---@return string? err
local function function_build(p, fn)
  local before = {}
  for mod in pairs(package.loaded) do
    before[mod] = true
  end
  local borrowed = borrow(p)
  local callback_form = debug.getinfo(fn, 'u').nparams >= 2
  log.debug(
    'build',
    '%s: Lua build%s, borrows the runtimepath for %s',
    p.name,
    callback_form and ' (callback form)' or '',
    borrowed
  )
  local ok, err
  if callback_form then
    local task = async.spawn(
      'pep build ' .. p.name,
      ---@async
      function()
        local done_ok, msg = async.callback(function(done)
          local called = false
          local function once(...)
            called = true
            done(...)
          end
          local fine, raised = pcall(fn, p, once)
          if not fine then
            if called then
              events.report(
                ('build of `%s` raised after done(): %s'):format(p.name, raised),
                vim.log.levels.WARN,
                p.name
              )
            else
              once(false, tostring(raised))
            end
          end
        end)
        if done_ok == false then
          error(msg or 'failed', 0)
        end
      end
    )
    ok, err = pcall(async.timeout, M.timeout, task)
    if not ok and err == 'timeout' then
      err = ('did not call done() within %ds'):format(M.timeout / 1000)
    end
  else
    local t = uv.hrtime()
    local task = async.spawn('pep build ' .. p.name, fn, p)
    -- Done already: it never awaited, so it held Neovim the whole time. Say how to fix it.
    local held = task:completed() and (uv.hrtime() - t) / 1e6 or 0
    ok, err = async.pawait(task)
    if held > 1000 then
      local msg = ('build held Neovim %.1fs; await in it (vim.async) or use function(p, done)'):format(held / 1000)
      events.report(msg, vim.log.levels.WARN, p.name)
    end
  end
  async.main()
  restore(borrowed, before)
  return not ok and tostring(err) or nil
end

-- A `:Cmd` build of a plugin `cond` turned off: it cannot run, and has not failed. Its
-- marker stays, so turning the plugin on (pep.enable()) runs the build then.
local OFF = {}

--- The steps of a build: a list as it is, anything else as a list of one.
---@param b pep.Build
---@return (string|function)[]
function M.steps(b)
  return type(b) == 'table' and b or { b }
end

--- Whether `cmd` runs something real: a command Neovim knows that is not pep's stub
--- for a `cmd` trigger, which would load the plugin and wait for this very build.
---@param cmd string
---@return boolean
local function runnable(cmd)
  local ok, parsed = pcall(api.nvim_parse_cmd, cmd, {})
  if not ok then
    return false
  end
  local def = api.nvim_get_commands({})[parsed.cmd]
  return def ~= nil and not require('pep.handler').is_cmd_stub(def, parsed.cmd)
end

---@type fun()[] `:Cmd` builds waiting for their plugin to be armed
local unarmed = {}

--- Let the `:Cmd` builds waiting for their plugin to be armed look again. init.lua calls
--- this each time it has armed a batch.
function M.release()
  local list = unarmed
  unarmed = {}
  for _, done in ipairs(list) do
    done()
  end
end

--- An Ex command. It comes from the plugin itself, which needs two things: Neovim has
--- started, so its plugin/ files and yours have run, and the plugin is armed. The plugin
--- then goes on the runtimepath with its plugin/ files, which define most commands, and
--- is not loaded: its config waits for its trigger. Only a command its config defines
--- makes the build load it first.
---@async
---@param p pep.Plugin
---@param cmd string
---@return string|table? err OFF: the plugin is off, and the build waits until it is on
local function cmd_build(p, cmd)
  log.debug('build', '%s: :%s once Neovim has started and the plugin is armed', p.name, cmd)
  async.entered(false)
  while p.state == 'registered' do
    async.callback(function(done)
      unarmed[#unarmed + 1] = done
    end)
  end
  if p.state == 'disabled' then
    return OFF
  end
  local loader = require('pep.loader')
  if p.state ~= 'loaded' then
    loader.packadd(p)
  end
  if p.state ~= 'loaded' and not runnable(cmd) then
    log.debug('build', '%s: :%s needs the plugin loaded first', p.name, cmd)
    -- Not building while it loads: loading it must not wait for this build, which waits for the load.
    state.activity(p, nil)
    local ok, loaded = async.pawait(loader.load(p, 'build'))
    state.activity(p, 'building')
    if not (ok and loaded) then
      return 'the plugin did not load: ' .. p.state
    end
  end
  return in_slot(
    p.name,
    ---@async
    function()
      async.main()
      local ok, err = pcall(vim.cmd --[[@as function]], cmd)
      return not ok and tostring(err) or nil
    end
  )
end

---@param p pep.Plugin
---@param start integer hrtime
---@param err? string
---@param output? string
local function finish(p, start, err, output)
  if vim.v.exiting ~= vim.NIL then
    -- Quitting killed it: it keeps its marker, and says nothing.
    log.debug('build', '%s: cut off by quitting, keeps its marker', p.name)
    return
  end
  log.debug(
    'build',
    '%s: %s in %.1fms',
    p.name,
    err and ('failed: ' .. err:match('^[^\n]*')) or 'done',
    (uv.hrtime() - start) / 1e6
  )
  p.built = { ok = err == nil, ms = (uv.hrtime() - start) / 1e6 }
  if p.activity == 'building' then
    state.activity(p, nil)
  end
  -- Failed too: a failed build waits for you or the next update. Only a build cut off
  -- by quitting keeps its marker, and runs again at the next start.
  os.remove(marker(p))
  if err then
    events.report(('build of `%s` failed: %s'):format(p.name, err), vim.log.levels.ERROR, p.name)
  end
  if events.has('Build') then
    local ms = (uv.hrtime() - start) / 1e6
    events.emit('Build', { plugin = p, ok = err == nil, ms = ms, err = err, output = output })
  end
end

---@async
---@param p pep.Plugin
---@param opts { when_ui?: boolean }
local function run(p, opts)
  local steps = M.steps(assert(p.data.build, 'no build'))
  local lua = vim.iter(steps):any(function(b)
    return type(b) == 'function'
  end)
  log.debug(
    'build',
    '%s: build %s%s',
    p.name,
    table.concat(
      vim.tbl_map(function(b)
        return type(b) == 'string' and b or 'function'
      end, steps),
      ', '
    ),
    opts.when_ui and ', once the UI is up' or ''
  )
  if opts.when_ui and vim.v.vim_did_enter == 0 then
    -- Once the UI is up, so Neovim draws before a build that holds it.
    async.entered(require('pep').ui_coming())
    async.tick()
  elseif lua then
    -- A Lua build borrows the runtimepath; during startup Neovim would source the
    -- plugin/ files of whatever is on it. Shell builds touch nothing, so they start now.
    async.entered(false)
  end
  async.write(marker(p), '')
  p.build_log = {}
  local start = uv.hrtime()
  local ok, err, output = pcall(
    ---@async
    function()
      local said = {}
      for _, b in ipairs(steps) do
        local err, out
        if type(b) == 'function' then
          err = in_slot(p.name, function_build, p, b)
        elseif b:sub(1, 1) == ':' then
          -- Takes a slot only to run the command: before, it may wait for its plugin to load.
          err = cmd_build(p, b:sub(2))
        else
          err, out = in_slot(p.name, shell_build, p, b)
        end
        if out and out ~= '' then
          said[#said + 1] = out
        end
        if err then
          return err, table.concat(said, '\n')
        end
      end
      return nil, table.concat(said, '\n')
    end
  )
  async.main()
  if ok and err == OFF then
    log.debug('build', '%s: off; its build runs once it is turned on', p.name)
    if p.activity == 'building' then
      state.activity(p, nil)
    end
    return
  end
  if ok then
    finish(p, start, err --[[@as string?]], output)
  else
    finish(p, start, tostring(err))
  end
end

--- Run a plugin's `build`, unless it is running already: `b` pressed again, or an add
--- while it runs. It counts as building from now on, so a load waits for it, even while
--- the build itself still waits for the UI, for its plugin to be armed or for a slot.
---@param p pep.Plugin
---@param opts? { when_ui?: boolean } wait for the UI first
---@return vim.async.Task?
function M.start(p, opts)
  if not p.data.build or not p.path then
    return
  end
  if M.running(p) then
    log.debug('build', '%s: its build is running already', p.name)
    return p.task.build
  end
  p.task = p.task or {}
  state.activity(p, 'building')
  return async.future('pep build ' .. p.name, function(handle)
    p.task.build = handle
  end, run, p, opts or {})
end

return M
