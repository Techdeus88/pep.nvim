-- Loading one plugin: its builds and dependencies first, then packadd, opts, config and
-- after. Each load is a task of the plugin's own (p.task.load), started once and awaited
-- by every trigger that asks meanwhile, so a second trigger never loads it twice.
-- A plugin moves pending -> loading -> loaded or failed. Loading never raises into
-- whatever asked for it; a failure is reported and recorded on the plugin.

local async = require('pep.async')
local events = require('pep.events')
local state = require('pep.state')
local log = require('pep.log')

local api, uv = vim.api, vim.uv

local M = {}

-- Load sequence number, for the order plugins loaded in.
local count = 0

--- Record and announce one part of a load, begun at hrtime `t`.
---@param p pep.Plugin
---@param name 'init'|'packadd'|'opts'|'config'|'after'
---@param t integer hrtime
---@param ok boolean
function M.step(p, name, t, ok)
  p.step = nil
  p.steps = p.steps or {}
  p.steps[name] = { ok = ok, ms = (uv.hrtime() - t) / 1e6 }
  log.debug('loader', '%s: %s %s in %.1fms', p.name, name, ok and 'done' or 'failed', (uv.hrtime() - t) / 1e6)
  if events.has('Step') then
    events.emit('Step', { plugin = p, name = name, start = t, ms = (uv.hrtime() - t) / 1e6, ok = ok })
  end
end

--- Run one of the spec's functions in a task of its own, a child of the one running now,
--- so it may await whatever it likes. Its error comes back with the traceback of where it
--- was raised.
---@async
---@param p pep.Plugin
---@param name string what it is, for errors and Step
---@param fn function
---@return boolean ok, any result or error
local function call(p, name, fn, ...)
  local t = uv.hrtime()
  p.step = name
  local args = vim.F.pack_len(...)
  local task = async.child(('%s %s'):format(p.name, name), function()
    local r = vim.F.pack_len(xpcall(fn, events.traceback, vim.F.unpack_len(args)))
    if not r[1] then
      error(r[2], 0)
    end
    return unpack(r, 2, r.n)
  end)
  local ok, res = async.pawait(task)
  if name == 'init' or name == 'opts' or name == 'config' or name == 'after' then
    M.step(p, name, t, ok)
  end
  return ok, res
end

--- Call a spec hook (init, opts, config, after), protected and awaited.
---@async
---@param p pep.Plugin
---@param name 'init'|'opts'|'config'|'after'
---@return boolean ok, any result or error
function M.hook(p, name, ...)
  local fn = p.data[name]
  if type(fn) ~= 'function' then
    return true, nil
  end
  log.debug('loader', '%s: %s', p.name, name)
  local ok, res = call(p, name, fn, p, ...)
  if not ok then
    res = ('%s: %s'):format(name, res)
  end
  return ok, res
end

---@param s string
---@return string
local function norm(s)
  return (s:lower():gsub('^n?vim[-_.]', ''):gsub('[-_.]n?vim$', ''):gsub('%.lua$', ''):gsub('[^%w]', ''))
end

--- The module whose setup() gets opts: `main`, the one in lua/ named like the
--- plugin or its repo, the one its dotted name is the path of (`mini.ai` is
--- lua/mini/ai.lua), or the only one there.
---@param p pep.Plugin
---@return string
local function main_module(p)
  if p.data.main then
    return p.data.main
  end
  local lua = vim.fs.joinpath(p.path, 'lua')
  local names = { p.name, p.src:gsub('%.git$', ''):match('[^/]+$') or '' }
  local wanted = { norm(names[1]), norm(names[2]) }
  local mods, seen = {}, {}
  for entry, kind in vim.fs.dir(lua) do
    if kind == 'link' then
      local stat = uv.fs_stat(vim.fs.joinpath(lua, entry))
      kind = stat and stat.type or kind
    end
    local mod = kind == 'directory' and entry or entry:match('^(.+)%.lua$')
    -- `other.lua` beside `other/` is one module, not two.
    if mod and not seen[mod] then
      seen[mod] = true
      if norm(mod) == wanted[1] or norm(mod) == wanted[2] then
        return mod
      end
      mods[#mods + 1] = mod
    end
  end
  for _, name in ipairs(names) do
    if name:find('.', 1, true) then
      local file = vim.fs.joinpath(lua, (name:gsub('%.', '/')))
      if uv.fs_stat(file .. '.lua') or uv.fs_stat(file .. '/init.lua') then
        return name
      end
    end
  end
  if #mods == 1 then
    return mods[1]
  end
  table.sort(mods)
  error(('cannot tell which module gets opts (%s); set `main`'):format(table.concat(mods, ', ')), 0)
end

--- opts, then config: config(p, opts), or require(main).setup(opts). Each may await.
--- `opts = false` is no opts; `config = false` calls no setup(), whatever opts say.
---@async
---@param p pep.Plugin
---@return boolean ok, string? err
local function configure(p)
  local d = p.data
  local opts = d.opts
  if type(opts) == 'function' then
    -- Return a table, or fill in the empty one given.
    local given = {}
    local ok, res = M.hook(p, 'opts', given)
    if not ok then
      return false, res
    end
    if res == nil then
      res = given
    end
    if type(res) ~= 'table' then
      return false, 'opts: the function must return a table or nil'
    end
    opts = res
  elseif opts == false then
    opts = nil
  elseif opts ~= nil and type(opts) ~= 'table' then
    return false, ('opts: must be a table, a function or false, got %s'):format(type(opts))
  end
  -- What the plugin was given, for the UI's spec view.
  p.opts_used = opts
  if type(d.config) == 'function' then
    return M.hook(p, 'config', opts or {})
  end
  if d.config == true or (opts ~= nil and d.config ~= false) then
    local ok, err = call(p, 'config', function()
      local main = main_module(p)
      log.debug('loader', '%s: config: require(%q).setup(opts)', p.name, main)
      p.main_used = main
      local mod = require(main)
      if type(mod) ~= 'table' or type(mod.setup) ~= 'function' then
        error(('`%s` has no setup(); set `main` or `config`'):format(main), 0)
      end
      mod.setup(opts or {})
    end)
    return ok, not ok and ('config: ' .. tostring(err)) or nil
  end
  log.debug('loader', '%s: no setup() to call', p.name)
  return true
end

-- packadd -------------------------------------------------------------------

---@param path string
---@return string
local function real(path)
  -- Normalized after: on Windows fs_realpath gives backslashes.
  return vim.fs.normalize(uv.fs_realpath(path) or path)
end

--- Source the plugin's after/plugin/ files, skipping those in `done`.
---@param p pep.Plugin
---@param done? table<string, true> real paths already sourced
local function source_after(p, done)
  -- Most plugins have no after/: skip the recursive glob for them.
  if not p.path or not uv.fs_stat(p.path .. '/after') then
    return
  end
  for _, f in ipairs(vim.fn.glob(p.path .. '/after/plugin/**/*.{vim,lua}', false, true)) do
    if not (done and done[real(f)]) then
      vim.cmd.source({ f, magic = { file = false } })
    end
  end
end

-- Plugins packadded after init.lua but before VimEnter, a file on the command line
-- triggering an ft plugin say. Neovim's after/plugin/ pass may already be over by
-- then, so VimEnter sources what it missed, and only that.
---@type pep.Plugin[]
local late = {}

local function source_late()
  local done = {}
  for _, info in ipairs(vim.fn.getscriptinfo()) do
    done[real(info.name)] = true
  end
  for _, p in ipairs(late) do
    source_after(p, done)
  end
  late = {}
end

--- Whether `path` is on the runtimepath as written there. A plain compare: realpath on
--- every entry for every load cost ~40 ms over 50 plugins.
---@param path string
---@return boolean
local function on_rtp(path)
  -- A search of the option's text: no list of every entry for each plugin that loads.
  -- In the option a comma in a path is `\,`.
  return (',' .. vim.o.runtimepath .. ','):find(',' .. path:gsub(',', '\\,') .. ',', 1, true) ~= nil
end

--- Whether any of the plugin/ or after/plugin/ files under `path` ran.
---@param path string
---@return boolean
local function sourced(path)
  local dir = real(path)
  for _, info in ipairs(vim.fn.getscriptinfo()) do
    local name = real(info.name)
    if vim.startswith(name, dir .. '/plugin/') or vim.startswith(name, dir .. '/after/plugin/') then
      return true
    end
  end
  return false
end

--- What :packadd does, for a local plugin, whose folder is in no pack directory. With
--- `bang`, only the runtimepath: Neovim's startup pass sources the rest.
---@param p pep.Plugin
---@param bang boolean
local function add_dir(p, bang)
  if not on_rtp(p.path) then
    vim.opt.rtp:prepend(p.path)
  end
  local after = p.path .. '/after'
  if uv.fs_stat(after) and not on_rtp(after) then
    vim.opt.rtp:append(after)
  end
  if bang then
    return
  end
  local function source(pattern)
    for _, f in ipairs(vim.fn.glob(p.path .. pattern, false, true)) do
      vim.cmd.source({ f, magic = { file = false } })
    end
  end
  source('/plugin/**/*.vim')
  source('/plugin/**/*.lua')
  if vim.g.did_load_filetypes then
    vim.cmd('augroup filetypedetect')
    source('/ftdetect/*.{vim,lua}')
    vim.cmd('augroup END')
  end
end

---@param p pep.Plugin
---@param bang boolean
local function add(p, bang)
  if p.dir then
    return add_dir(p, bang)
  end
  vim.cmd.packadd({ vim.fn.escape(p.name, ' '), bang = bang, magic = { file = false } })
end

--- Put a plugin on the runtimepath and source its plugin/ files, as :packadd does, plus
--- what :packadd leaves out at each moment of startup.
---@param p pep.Plugin
function M.packadd(p)
  -- Already on the runtimepath, put there by your init.lua: pep itself, say, or a
  -- plugin you packadd yourself. Its plugin/ files ran then; again would run them twice.
  -- A running build only borrowed the path, so they ran only if startup came meanwhile.
  local borrowed = package.loaded['pep.build'] and require('pep.build').borrowed or {}
  if p.path and on_rtp(p.path) and (not borrowed[p.path] or sourced(p.path)) then
    log.debug('loader', '%s: packadd: on the runtimepath already, its plugin/ files ran', p.name)
    return
  end
  -- While init.lua runs, Neovim's load-plugins step sources plugin/ and
  -- after/plugin/ later, in normal startup order; :packadd! only adds the path.
  if vim.v.vim_did_init == 0 then
    log.debug('loader', '%s: packadd! %s (during init.lua: Neovim sources plugin/ later)', p.name, p.path)
    add(p, true)
    return
  end
  log.debug('loader', '%s: packadd %s', p.name, p.path)
  add(p, false)
  if vim.v.vim_did_enter == 0 then
    log.debug('loader', '%s: its after/plugin/ waits for VimEnter', p.name)
    if #late == 0 then
      api.nvim_create_autocmd('VimEnter', { once = true, callback = source_late })
    end
    late[#late + 1] = p
    return
  end
  -- After startup :packadd does not source after/plugin/.
  source_after(p)
  -- :packadd sourced its ftdetect/; buffers opened before it never saw them.
  if #vim.fn.glob(p.path .. '/ftdetect/*.{vim,lua}', false, true) > 0 then
    log.debug('loader', '%s: has ftdetect/: detecting filetypes again', p.name)
    for _, b in ipairs(api.nvim_list_bufs()) do
      if api.nvim_buf_is_loaded(b) and vim.bo[b].buftype == '' and vim.bo[b].filetype == '' then
        api.nvim_buf_call(b, function()
          vim.cmd('filetype detect')
        end)
      end
    end
  end
end

-- load ----------------------------------------------------------------------

--- A build that must end before `p` loads: its own, or that of any dependency not
--- loaded yet, however deep.
---@param p pep.Plugin
---@param seen? table<pep.Plugin, true>
---@return pep.Plugin?
function M.building(p, seen)
  seen = seen or {}
  if seen[p] then
    return
  end
  seen[p] = true
  if p.activity == 'building' then
    return p
  end
  for _, name in ipairs(p.deps) do
    local d = state.plugins[name]
    local b = d and d.state ~= 'loaded' and M.building(d, seen)
    if b then
      return b
    end
  end
end

-- Why a dependency did not load, by its state.
local dep_why = {
  disabled = 'is disabled',
  failed = 'failed to load',
  registered = 'is not installed yet',
  pending = 'did not load',
}

---@param p pep.Plugin
---@param reason string
---@param err string
local function fail(p, reason, err)
  p.err = err
  state.set(p, 'failed', reason)
  events.report(('`%s` failed to load: %s'):format(p.name, err), vim.log.levels.ERROR, p.name)
  -- Always emitted: it is also the `User pepLoadError` autocmd.
  events.emit('LoadError', { plugin = p, reason = reason, err = err })
end

--- Wait until no build `p` needs is running. A build's own task ends it, so this is
--- only ever waiting, never polling.
---@async
---@param p pep.Plugin
---@param reason string
local function wait_builds(p, reason)
  local b = M.building(p)
  if b and events.has('LoadWait') then
    events.emit('LoadWait', { plugin = p, reason = reason, build = b })
  end
  while b do
    local t = b.task and b.task.build
    if not t or t:completed() then
      -- Marked building with no task: a bug, but never wait forever on it.
      log.debug('loader', '%s: %s is marked building with no build running', p.name, b.name)
      break
    end
    log.debug('loader', '%s: waits for the build of %s', p.name, b.name)
    async.pawait(t)
    b = M.building(p)
  end
end

---@async
---@param p pep.Plugin
---@param reason string
---@param retry? boolean load again what failed to load, its dependencies too
---@return boolean loaded, string? cancelled why LoadPre stopped it
local function run(p, reason, retry)
  log.debug('loader', '%s: load (%s), state %s', p.name, reason, p.state)
  if p.state ~= 'pending' then
    return p.state == 'loaded'
  end
  -- Its build makes something it needs: load once the build ends.
  wait_builds(p, reason)
  if p.state ~= 'pending' then
    return p.state == 'loaded'
  end
  async.main()
  local pre = events.has('LoadPre') and events.emit('LoadPre', { plugin = p, reason = reason }) or {}
  if pre.cancel then
    local why = pre.cancel_reason or 'cancelled'
    log.debug('loader', '%s: LoadPre cancelled it: %s', p.name, why)
    events.report(('`%s` not loaded: %s'):format(p.name, why))
    return false, why
  end

  -- A failed load tried again starts over.
  p.steps = { init = (p.steps or {}).init }
  state.set(p, 'loading', reason)
  for _, name in ipairs(p.deps) do
    local d = state.plugins[name]
    if p.cut and p.cut[name] then
      -- graph.lua cut this edge to break a cycle in your specs: started, not waited for.
      log.debug('loader', '%s: dependency %s started, not waited for (a cycle)', p.name, name)
      M.load(d, 'dep of ' .. p.name)
    else
      log.debug('loader', '%s: dependency %s first', p.name, name)
      local ok, err = async.pawait(M.load(d, 'dep of ' .. p.name, retry))
      if not ok and err == async.CYCLE then
        -- A cycle no spec shows, through a config of yours.
        events.report(('dependency cycle: `%s` and `%s`'):format(p.name, name), vim.log.levels.WARN)
      elseif d.state ~= 'loaded' then
        -- No build is running anywhere below (waited for above), so it will not load
        -- later either: disabled, failed, cancelled or not installed. Loading without
        -- it would only fail in a stranger way.
        require('pep.handler').disarm(p)
        fail(p, reason, ('dependency `%s` %s'):format(name, dep_why[d.state] or d.state))
        return false
      end
    end
  end
  async.main()

  local handler = require('pep.handler')
  -- Before packadd, so a stub never shadows or deletes what the plugin defines.
  handler.disarm(p, true)
  require('pep.disk').rev(p)
  local catch_up = p.data.replay and p.when == 'later' and handler.catch_up()

  local t0 = uv.hrtime()
  p.step = 'packadd'
  local ok, err = pcall(M.packadd, p)
  M.step(p, 'packadd', t0, ok)
  local t1 = uv.hrtime()
  if ok then
    ok, err = configure(p)
  end
  if ok then
    ok, err = M.hook(p, 'after')
  end
  local t2 = uv.hrtime()
  async.main()
  if not ok then
    fail(p, reason, tostring(err))
    return false
  end

  count = count + 1
  p.order = count
  p.load_ms = (t2 - t0) / 1e6
  -- Kept on the record, so pep.stats() needs nothing that listened at the time.
  p.load_times = { packadd = (t1 - t0) / 1e6, config = (t2 - t1) / 1e6 }
  handler.loaded(p)
  state.set(p, 'loaded', reason)
  -- Always emitted: it is also the `User pepLoad` autocmd.
  events.emit('Load', { plugin = p, reason = reason, ms = { packadd = (t1 - t0) / 1e6, config = (t2 - t1) / 1e6 } })
  log.debug(
    'loader',
    '%s: loaded (%s) #%d: packadd %.1fms, config %.1fms',
    p.name,
    reason,
    count,
    (t1 - t0) / 1e6,
    (t2 - t1) / 1e6
  )
  if catch_up then
    log.debug('loader', '%s: replay the events it missed', p.name)
    catch_up()
  end
  return true
end

--- How many plugins have loaded this session: each loaded plugin's `order` is at most this.
---@return integer
function M.loads()
  return count
end

--- The plugin's load: the one under way, or a new one. The task ends with `loaded`, and
--- why LoadPre cancelled it when it did. It is the plugin's own: closing a task that
--- awaits it does not stop it.
---@param p pep.Plugin
---@param reason string 'now', 'later', 'event BufReadPost', 'dep of x', ...
---@param retry? boolean you asked by name: a plugin whose load failed tries again
---@return vim.async.Task
function M.load(p, reason, retry)
  p.task = p.task or {}
  local t = p.task.load
  if retry and p.state == 'failed' and p.failed_in == 'load' and not (t and not t:completed()) then
    log.debug('loader', '%s: failed to load before (%s); %s tries again', p.name, p.err, reason)
    p.err, p.failed_in = nil, nil
    state.set(p, 'pending', 'retry')
  end
  -- The same task for every caller, finished or not. Only a plugin back to pending (a
  -- LoadPre that stopped it, a respec that revived it) gets a new one.
  if t and (not t:completed() or p.state ~= 'pending') then
    log.debug('loader', '%s: %s asks; the load %s', p.name, reason, t:completed() and 'is over' or 'is under way')
    return t
  end
  return async.future('pep load ' .. p.name, function(handle)
    p.task.load = handle
  end, function()
    local r = vim.F.pack_len(pcall(run, p, reason, retry))
    if r[1] then
      return unpack(r, 2, r.n)
    end
    -- A bug in pep, or the load was closed: never leave the plugin stuck in loading.
    if p.state == 'loading' then
      fail(p, reason, tostring(r[2]))
    elseif r[2] ~= 'closed' then
      events.report(('loading `%s`: %s'):format(p.name, r[2]), vim.log.levels.ERROR, p.name)
    end
    return false
  end)
end

--- Start a plugin's load where nothing may wait, require() and a command's completion,
--- and say how it went if it is over already. A load with nothing to wait for (no build,
--- no config that awaits) is: it ran before this returns.
---@param p pep.Plugin
---@param reason string
---@return boolean? loaded nil while the load is still under way
---@return string? why LoadPre stopped it, or what went wrong
function M.load_at_once(p, reason)
  local t = M.load(p, reason)
  local ok, loaded, why = async.result(t)
  log.debug('loader', '%s: at once (%s): %s', p.name, reason, ok == nil and 'still under way' or tostring(loaded))
  if ok == nil then
    -- Under way, and waiting on the very load asking: say so, it never ends otherwise.
    if async.cycle(t) then
      return false, async.CYCLE
    end
    return nil
  elseif not ok then
    return false, tostring(loaded)
  end
  return loaded == true, why
end

return M
