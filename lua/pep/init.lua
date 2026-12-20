-- Public API and the startup sequence:
-- collect specs -> register -> vim.pack.add -> init hooks -> arm -> now, then later.
--
-- Startup is two tasks. The first hands what is on disk to vim.pack, runs init hooks,
-- arms every plugin and loads the `now` ones: setup() waits for it while init.lua runs,
-- so what follows setup() there finds them loaded. The second, on a first start or when
-- plugins are missing, waits for the UI, so the window can show them install, then
-- installs, arms and loads them.
--
-- The plugin of your `colorscheme` comes first in both (theme.lua).

local addon = require('pep.addon')
local async = require('pep.async')
local build = require('pep.build')
local disk = require('pep.disk')
local events = require('pep.events')
local handler = require('pep.handler')
local keep = require('pep.keep')
local loader = require('pep.loader')
local modules = require('pep.modules')
local spec = require('pep.spec')
local state = require('pep.state')
local theme = require('pep.theme')
local updates = require('pep.updates')
local log = require('pep.log')

local levels, hrtime = vim.log.levels, vim.uv.hrtime
---@class pep.Api what `require('pep')` gives; add-ons offer more, while they are on
local M = {}

---@class pep.Import
---@field import string|string[] module paths or directories to read, as roots

---@class pep.Opts
---@field confirm? boolean ask before installing or updating; default true. Deleting always asks
---@field defer? boolean|fun():boolean wait for the UI before installing missing plugins; default true
---@field build_timeout? integer seconds a `function(p, done)` build may take to call done(); default 300
---@field colorscheme? string your colorscheme, `oxocarbon` say: its plugin installs and loads before all others,
---and pep applies it then. default: pep leaves your colors alone
---@field dev? string the folder `dev = true` plugins load from, each in a folder named like it
---@field self? boolean|table keep pep itself updated through vim.pack; a table pins it; default true
---@field module? boolean require() of a plugin's module loads the plugin; default true
---@field disable_runtime? string|string[] the runtime plugins to disable, or one of them
---@field addons? boolean|table<string, pep.AddonValue> by name: false leaves one out, a table gives it options, a
---module name or a function puts yours in its place; `false` for all: pep alone, which installs, builds, loads,
---checks and updates as ever. Default: pep's own, all on
---@field debug? boolean log every step pep takes to the session's log file (:Pep log); default false
---@field start_time? integer `vim.uv.hrtime()` your init.lua took on its first line, for `stats()`;
---default: when the OS started Neovim
---@field specs? string|(string|pep.Spec|pep.Spec[]|pep.Import)[]|pep.Import module paths, directories or
---or specs; default { import = { "plugins" } }

---@type pep.Opts
M.default_opts = {
  confirm = true,
  defer = true,
  build_timeout = 300,
  self = true,
  -- Process start, for the startup stat. Only the host's own `init.lua` can take it (this
  -- plugin is not loaded yet at that moment), so it is passed in rather than measured here.
  -- Without it, stats() counts from when the OS started the process (pep.clock).
  start_time = nil,
  disable_runtime = {
    'gzip',
    'tarPlugin',
  },
  module = true,
  debug = false,
  -- The only place in pep that knows an add-on by name.
  addons = {
    components = true,
    messages = true,
    stats = true,
    ui = true,
  },
  specs = {
    import = { 'plugins' },
  },
  dev = nil,
}

---@type pep.Opts? set by setup()
M.opts = nil

-- The type each option accepts. Used for validation and error messages.
---@type table<string, string[]>
local option_types = {
  addons = { 'table', 'boolean' },
  build_timeout = { 'number' },
  colorscheme = { 'string' },
  confirm = { 'boolean' },
  debug = { 'boolean' },
  defer = { 'boolean', 'function' },
  dev = { 'string' },
  disable_runtime = { 'table', 'string' },
  module = { 'boolean' },
  self = { 'boolean', 'table' },
  specs = { 'table', 'string' },
  start_time = { 'number' },
}

---@type { plugins: pep.Plugin[], confirm?: boolean, done?: boolean }? the batch waiting for the UI;
--- an add() meanwhile joins it
local deferred
-- Held from deciding what a batch installs until that is on disk. An add() while the batch
-- that waited for the UI installs would make vim.pack's first call before that one can:
-- it waits here, and finds that batch in place.
local installing = async.semaphore(1)

---@class pep.BaseStats
---@field startup_ms number
---@field source 'init'|'os'|'cpu' what it counts from
---@field count integer how many plugins your specs list

--- Time from the host's process start to a usable editor, frozen at UIEnter — the same point
--- every other manager measures to, before any VeryLazy work.
---
--- ASKED EARLIER, IT STILL ANSWERS. A dashboard paints before UIEnter and asks then; returning nil
--- there sent it to its own fallback, which measures elapsed time at the moment of asking — and on
--- a redraw seconds later that reads as a 14-second startup. Before the freeze this returns the
--- live elapsed time, which is the honest answer to "how long has starting taken so far".
---
--- It counts from your `start_time`, or, with none, from when the OS started Neovim, which
--- also covers Neovim's own startup before init.lua. `source` says which: 'init' for
--- `start_time`, 'os', or 'cpu' where the OS could not say (CPU time so far: a few ms short).
---@return pep.BaseStats
function M.base_stats()
  local start, source = M.start_time()
  return {
    startup_ms = state.startup_ms or (vim.uv.hrtime() - start) / 1e6,
    source = source,
    count = state.list ~= nil and vim.tbl_count(state.list) or 0,
  }
end

--- What the startup stat counts from, as a `vim.uv.hrtime()` value, and where it came from.
---@return integer start
---@return 'init'|'os'|'cpu' source
function M.start_time()
  local t = M.opts and M.opts.start_time
  local os_start, source = require('pep.clock').process_start()
  -- One from another clock (os.time(), say) is in the future, or before Neovim started.
  -- The CPU fallback reads late, so only the OS start is a floor.
  if type(t) == 'number' and t <= vim.uv.hrtime() and (source ~= 'os' and t > 0 or t >= os_start - 10e6) then
    return t, 'init'
  end
  return os_start, source
end

--- Freeze the startup stat at whichever comes first: UIEnter is where a usable editor is,
--- but headless Neovim never fires it, and a dashboard can draw before it.
local function freeze_startup()
  local function freeze(why)
    if state.startup_ms == nil then
      local start, source = M.start_time()
      state.startup_ms = (vim.uv.hrtime() - start) / 1e6
      log.debug('stats', 'startup %.1fms at %s, from %s', state.startup_ms, why, source)
    end
  end
  if vim.v.vim_did_enter == 1 then
    -- setup() after startup: it is over, so this is as close as pep can tell.
    return freeze('setup')
  end
  -- The OS is asked now, so the CPU fallback reads as early as it can.
  M.start_time()
  vim.api.nvim_create_autocmd({ 'UIEnter', 'VimEnter' }, {
    group = vim.api.nvim_create_augroup('pep.stats', { clear = true }),
    callback = function(ev)
      freeze(ev.event)
      return true
    end,
  })
end

--- Whether a UI will attach. Replaceable for tests.
---@return boolean
function M.ui_coming()
  return handler.ui_coming()
end

--- Done: setup() has read the specs and loaded the `now` plugins. When a batch
--- waits for the UI, that is once the batch has installed and started.
---@param installed? integer how many plugins this start installed
local function done(installed)
  log.debug('setup', 'Done: %d plugins installed', installed or 0)
  events.emit('Done', {})
end

---@param opts pep.Opts
local function validate(opts)
  local wrong = {}
  local function check(name, types, default)
    local got = type(opts[name])
    if opts[name] ~= nil and not vim.list_contains(types, got) then
      local using = vim.inspect(default):gsub('%s+', ' ')
      local msg = 'setup(): `%s` should be a %s, got %s, using %s'
      wrong[#wrong + 1] = msg:format(name, table.concat(types, ' or a '), got, using)
      opts[name] = default
    end
  end
  local names = vim.tbl_keys(option_types)
  table.sort(names)

  for _, name in ipairs(names) do
    check(name, option_types[name], vim.deepcopy(M.default_opts[name]))
  end
  return wrong
end

local function caller()
  local info = debug.getinfo(3, 'S')
  if info and info.source then
    return { file = info.source:gsub('^@', '') or '?' }
  end
end

--- Neovim's own plugins that disable_runtime kept from loading, by name.
---@type string[]
M.runtime_off = {}

--- Keep the plugins of $VIMRUNTIME/plugin that you name from loading at startup:
--- 'netrwPlugin', 'gzip', 'tarPlugin', 'zip', 'tutor', 'tohtml', 'rplugin' and so on,
--- by file name. They have no common switch to turn them off, so for startup's own
--- pass a SourceCmd autocmd stands in for each of those files and sources only the
--- others. After startup it is gone: :runtime and :source work as usual.
---@param given string|string[]
local function disable_runtime(given)
  local names = type(given) == 'table' and given or { given } ---@type string[]
  if #names == 0 then
    return
  end
  if vim.v.vim_did_init == 1 then
    return events.report('disable_runtime works only from init.lua, before Neovim loads its plugins', levels.WARN)
  end
  local dir = vim.fs.joinpath(vim.env.VIMRUNTIME, 'plugin')
  local known, off = {}, {}
  for _, f in ipairs(vim.fn.glob(dir .. '/*.{vim,lua}', false, true)) do
    known[vim.fn.fnamemodify(f, ':t:r')] = true
  end
  for _, name in ipairs(names) do
    if known[name] then
      off[name] = true
      M.runtime_off[#M.runtime_off + 1] = name
    else
      local all = vim.tbl_keys(known)
      table.sort(all)
      events.report(
        ('disable_runtime: no runtime plugin `%s`; there are %s'):format(name, table.concat(all, ', ')),
        levels.WARN
      )
    end
  end
  log.debug('setup', 'disable_runtime: %s', #M.runtime_off > 0 and table.concat(M.runtime_off, ', ') or 'none known')
  if #M.runtime_off == 0 then
    return
  end
  local id = vim.api.nvim_create_autocmd('SourceCmd', {
    pattern = dir .. '/*',
    desc = 'pep: skip the runtime plugins in disable_runtime',
    callback = function(ev)
      if off[vim.fn.fnamemodify(ev.match, ':t:r')] then
        log.debug('setup', 'disable_runtime: skipped %s', ev.match)
        return
      end
      -- A SourceCmd stands in for Neovim's own sourcing, which fires these; without
      -- them the Profile view and anything else listening never sees the file.
      local autocmd = { pattern = ev.match, modeline = false }
      vim.api.nvim_exec_autocmds('SourcePre', autocmd)
      local ok, err = pcall(vim.cmd.source, { ev.match, magic = { file = false } })
      vim.api.nvim_exec_autocmds('SourcePost', autocmd)
      if not ok then
        error(err, 0)
      end
    end,
  })
  vim.api.nvim_create_autocmd('VimEnter', {
    once = true,
    callback = function()
      pcall(vim.api.nvim_del_autocmd, id)
    end,
  })
end

M.own_dir = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2))))

---@param name string
---@param start integer hrtime
local function phase(name, start)
  log.debug('phase', '%s: %.1fms', name, (hrtime() - start) / 1e6)
  if events.has('Phase') then
    events.emit('Phase', { name = name, ms = (hrtime() - start) / 1e6, start = start })
  end
end

--- `enabled` or `cond` set to false, or a function returning false, turns a plugin off.
--- A function that raises leaves it on, with a warning.
---@param p pep.Plugin
---@return boolean on, string? why
local function enabled(p)
  for _, k in ipairs({ 'enabled', 'cond' }) do
    local v = p.data[k]
    if k == 'cond' and p.cond_override then
      -- enable() turned it on for this session: `cond` no longer has a say.
      v = nil
    end
    if type(v) == 'function' then
      local ok, res = pcall(v, p)
      if not ok then
        events.report(('`%s`: %s raised, so it stays on: %s'):format(p.name, k, res), levels.WARN)
      elseif res == false then
        log.debug('setup', '%s: off, its %s function returned false', p.name, k)
        return false, k
      end
    elseif v == false then
      log.debug('setup', '%s: off, %s = false', p.name, k)
      return false, k
    end
  end
  return true
end

--- Whether pep asks before it installs or updates: the `confirm` option. It never
--- applies to deleting, which always asks.
---@return boolean
function M.confirms()
  return (M.opts or M.default_opts).confirm ~= false
end

---@class pep.AskReq
---@field verb string
---@field names string[]
---@field question? string
---@field footer? boolean the question is about pep itself, which has no row

--- Ask yes or no about plugins, and wait for the answer: whoever answers `Ask` asks it
--- their own way, else Neovim's confirm asks `question`.
---@async
---@param req pep.AskReq
---@return boolean yes
function M.ask(req)
  log.debug('ask', '%s %s?', req.verb, table.concat(req.names or {}, ', '))
  local yes = events.ask('Ask', req)
  if yes == nil then
    yes = vim.fn.confirm(req.question, '&Yes\n&No', 2) == 1
  end
  log.debug('ask', 'answered %s', yes and 'yes' or 'no')
  return yes == true
end

--- Ask before a batch installs, when `confirm` says to and someone answers `Ask`. Returns
--- what is left for vim.pack's own prompt: `confirm` as it was when nothing asked, false
--- after a yes, 'no' after a no.
---@async
---@param install pep.Plugin[]
---@param confirm? boolean
---@return boolean|'no'|nil
local function ask_install(install, confirm)
  local missing = {}
  for _, p in ipairs(confirm and install or {}) do
    if not vim.uv.fs_stat(disk.path_of(p)) then
      missing[#missing + 1] = p.name
    end
  end
  if #missing == 0 or not events.answered('Ask') then
    log.debug('install', 'ask: nothing to ask (%d missing)', #missing)
    return confirm
  end
  log.debug('install', 'ask: install %s?', table.concat(missing, ', '))
  local yes = events.ask('Ask', { verb = 'Install', names = missing })
  if yes == nil then
    log.debug('install', 'ask: no answer; vim.pack may ask')
    return confirm
  end
  log.debug('install', 'ask: answered %s', yes and 'yes' or 'no')
  return not yes and 'no' or false
end

--- Install a batch in one vim.pack.add call, telling the bus when it starts and ends.
---@async
---@param install pep.Plugin[]
---@param confirm? boolean|'no'
---@param release? boolean the batch that waited for the UI: it makes vim.pack's first call,
--- and each plugin is reported as it installs
---@return integer installed how many that were missing are on disk now
local function install_all(install, confirm, release)
  local t = hrtime()
  local missing = {}
  for _, p in ipairs(install) do
    if not vim.uv.fs_stat(disk.path_of(p)) then
      missing[#missing + 1] = p.name
    end
  end
  log.debug(
    'install',
    'batch of %d: %d missing [%s], confirm %s%s',
    #install,
    #missing,
    table.concat(missing, ', '),
    tostring(confirm),
    release and ", makes vim.pack's first call" or ''
  )
  if #missing > 0 and events.has('Installing') then
    events.emit('Installing', { names = missing })
  end
  local failed = {}
  for _, p in ipairs(disk.add(install, confirm, release)) do
    failed[#failed + 1] = p.name
    -- A plugin that was running when it was deleted stays as it was: nothing moves it to failed.
    if state.can(p, 'failed') then
      p.err = 'not installed'
      state.set(p, 'failed', 'install')
    end
  end
  local installed = #vim.tbl_filter(function(name)
    return not vim.list_contains(failed, name)
  end, missing)
  log.debug('install', 'batch done: %d installed, %d failed [%s]', installed, #failed, table.concat(failed, ', '))
  if #missing > 0 then
    local d = { names = missing, failed = failed, ms = (hrtime() - t) / 1e6 }
    if events.has('Installed') then
      events.emit('Installed', d)
    end
    events.report(require('pep.ops').summary('add', vim.tbl_extend('force', d, { each = release })))
  end
  phase('install', t)
  return installed
end

--- Turn off plugins only ever named as dependencies once every plugin needing them is off.
local function drop_unneeded()
  local changed = true
  while changed do
    changed = false
    local listed, needed = {}, {}
    for _, q in ipairs(state.list) do
      for _, name in ipairs(q.deps) do
        listed[name] = true
        needed[name] = needed[name] or q.state ~= 'disabled'
      end
    end
    for _, p in ipairs(state.list) do
      local waiting = p.state == 'registered' or p.state == 'pending'
      if waiting and p.dep_only and listed[p.name] and not needed[p.name] then
        log.debug('setup', '%s: off, only plugins that are off need it', p.name)
        handler.disarm(p)
        state.set(p, 'disabled', 'unneeded')
        changed = true
      end
    end
  end
end

--- Bring back the dependencies drop_unneeded() turned off, now that a plugin needs them.
---@param install pep.Plugin[] grows with those that need installing
---@param respecced? pep.Plugin[]
local function revive_needed(install, respecced)
  local queue = vim.list_extend(vim.list_slice(install), respecced or {})
  local i = 1
  while queue[i] do
    for _, name in ipairs(queue[i].deps) do
      local d = state.plugins[name]
      if d and d.state == 'disabled' and d.reason == 'unneeded' then
        log.debug('setup', '%s: back on, %s needs it', d.name, queue[i].name)
        d.reason = nil
        state.set(d, 'registered')
        install[#install + 1] = d
        queue[#queue + 1] = d
      end
    end
    i = i + 1
  end
end

--- The plugins `cond` turned off, with the dependencies only they need, however deep:
--- as in lazy.nvim, these install and stay on disk, but never load this session.
--- `enabled = false` is the one that keeps a plugin off disk.
---@param off pep.Plugin[]
---@return pep.Plugin[]
local function off_but_on_disk(off)
  local res, seen = {}, {}
  local queue = vim.tbl_filter(function(p)
    return p.state == 'disabled' and p.reason == 'cond'
  end, off)
  local i = 1
  while queue[i] do
    local p = queue[i]
    if not seen[p.name] then
      seen[p.name] = true
      res[#res + 1] = p
      for _, name in ipairs(p.deps) do
        local d = state.plugins[name]
        if d and d.state == 'disabled' and d.reason == 'unneeded' then
          queue[#queue + 1] = d
        end
      end
    end
    i = i + 1
  end
  return res
end

--- The plugins to hold until the UI is up, so the window can show them install:
--- none when nothing is missing or no UI is coming; the missing ones; or all of
--- them when the lockfile lists plugins that are not on disk, as on a new machine,
--- because the first vim.pack.add would install those during init.lua anyway.
---@async
---@param plugins pep.Plugin[]
---@return pep.Plugin[]
local function to_defer(plugins)
  local defer = (M.opts or M.default_opts).defer
  if type(defer) == 'function' then
    local ok, res = pcall(defer)
    defer = not ok or res ~= false
  end
  if defer == false or vim.v.vim_did_enter == 1 or not M.ui_coming() then
    log.debug(
      'setup',
      'defer: none (defer %s, started %s, UI coming %s)',
      tostring(defer),
      tostring(vim.v.vim_did_enter == 1),
      tostring(M.ui_coming())
    )
    return {}
  end
  local missing = vim.tbl_filter(function(p)
    return not vim.uv.fs_stat(disk.path_of(p))
  end, plugins)
  -- The lockfile matters only before vim.pack's first call of the session.
  if #missing > 0 and not disk.idle() and #disk.locked_missing() > 0 then
    log.debug('setup', 'defer: all %d, the lockfile lists plugins not on disk', #plugins)
    return plugins
  end
  log.debug('setup', 'defer: the missing ones, %s', missing)
  return missing
end

--- `wait` plus every plugin of `install` that needs one of them, however deeply:
--- one that loaded during init.lua would load without its dependency.
---@param wait pep.Plugin[]
---@param install pep.Plugin[]
---@return pep.Plugin[] in declaration order
local function with_dependents(wait, install)
  local held = {}
  for _, p in ipairs(wait) do
    held[p.name] = true
  end
  local grew = #wait > 0
  while grew do
    grew = false
    for _, p in ipairs(install) do
      if not held[p.name] and vim.iter(p.deps):any(function(d)
        return held[d]
      end) then
        held[p.name], grew = true, true
      end
    end
  end
  return vim.tbl_filter(function(p)
    return held[p.name]
  end, install)
end

--- Run the init hook of each new plugin, and arm it.
---@async
---@param plugins pep.Plugin[]
local function arm_new(plugins)
  for _, p in ipairs(plugins) do
    if p.state == 'registered' then
      log.debug('start', '%s: init, then arm', p.name)
      local ok, err = loader.hook(p, 'init')
      if not ok then
        events.report(('`%s` %s'):format(p.name, err), levels.ERROR, p.name)
      end
      async.main()
      -- Its init may have awaited, and an add() meanwhile turned it off (drop_unneeded).
      if p.state == 'registered' then
        state.set(p, 'pending')
        handler.arm(p)
      end
    end
  end
end

--- Load your colorscheme ahead of the batch its plugin is in, once that and all it needs
--- is on disk. Left to the batch when one of those is not, or has a build to run first.
---@async
local function start_theme()
  if theme.pick() then
    require('pep.graph').check(events.report)
  end
  local p = theme.plugin
  if not p or p.state ~= 'registered' then
    return
  end
  local group = theme.group()
  for _, q in ipairs(group) do
    local path = disk.path_of(q)
    if q.state == 'disabled' or q.state == 'failed' or not vim.uv.fs_stat(path) then
      log.debug('theme', '%s waits for the batch: %s is %s', p.name, q.name, q.state)
      return
    end
    q.path = q.path or path
    if q.data.build and build.interrupted(q) then
      log.debug('theme', '%s waits for the batch: %s has a build to run', p.name, q.name)
      return
    end
  end
  arm_new(group)
  -- Not waited for: a config of yours may await whatever it likes.
  handler.fire(p, 'now')
end

--- Run init hooks, arm every plugin on disk, then load what can load now.
---@async
---@param install pep.Plugin[]
---@param respecced? pep.Plugin[] pending plugins armed by a spec that has since changed
local function start(install, respecced)
  log.debug('start', 'start %s; respecced %s', install, respecced or {})
  local t = hrtime()
  for _, p in ipairs(respecced or {}) do
    handler.disarm(p)
    p.triggers = nil
    local on, why = enabled(p)
    if on then
      handler.arm(p)
    else
      state.set(p, 'disabled', why)
    end
  end
  if respecced and #respecced > 0 then
    drop_unneeded()
  end
  if theme.pick() then
    -- In what just installed: it still comes first.
    require('pep.graph').check(events.report)
  end
  arm_new(install)
  phase('init', t)
  -- `:Cmd` builds of plugins in this batch can run now they are armed.
  build.release()

  t = hrtime()
  log.debug('start', 'handler.start: now plugins, then the later queue')
  theme.settle(deferred ~= nil)
  handler.start()
  phase('now', t)
end

--- Install, init and arm new plugins, then load what can load now. Plugins that must
--- wait for the UI do all of that once it is up instead.
---@async
---@param added pep.Plugin[]
---@param confirm? boolean
---@param respecced? pep.Plugin[]
---@return vim.async.Task now the session's start; ends with how many plugins it installed
---@return vim.async.Task? first the batch that waits for the UI, when one does; ends likewise
---@return boolean? passed_on the task `now` lets go of `installing`, once its batch is in
local function plan(added, confirm, respecced)
  log.debug('activate', 'added %s; respecced %s', added, respecced or {})
  modules.set((M.opts or M.default_opts).module ~= false)
  local install, off = {}, {}
  for _, p in ipairs(added) do
    local on, why = enabled(p)
    if on then
      install[#install + 1] = p
    else
      state.set(p, 'disabled', why)
      off[#off + 1] = p
    end
  end
  revive_needed(install, respecced)
  drop_unneeded()
  install = vim.tbl_filter(function(p)
    return p.state ~= 'disabled'
  end, install)
  -- Off with `cond`: installed with the rest, asked about with the rest, and skipped by
  -- start(), which only inits and arms what is on.
  vim.list_extend(install, off_but_on_disk(off))
  local pinned = #disk.import_lazy_lock(install)
  if pinned > 0 then
    local msg = pinned == 1 and '1 plugin installs at the commit in lazy-lock.json'
      or ('%d plugins install at the commits in lazy-lock.json'):format(pinned)
    events.report(msg)
  end

  log.debug('activate', 'install %s', install)
  if deferred then
    -- add() while a batch waits: it joins the batch.
    log.debug('activate', 'a batch waits for the UI: these join it')
    vim.list_extend(deferred.plugins, install)
    return async.spawn('pep respec', start, {}, respecced)
  end

  local wait = with_dependents(to_defer(install), install)
  local now = #wait == 0 and install
    or vim.tbl_filter(function(p)
      return not vim.list_contains(wait, p)
    end, install)
  log.debug('activate', 'now %s; wait for the UI %s', now, wait)
  local first
  if #wait > 0 then
    -- When the whole batch waits (a first start, a new machine), pep.now() and
    -- pep.later() functions wait with it; when only some plugins are missing, the rest started.
    handler.held = #now == 0
    deferred = { plugins = wait, confirm = confirm }
    -- What is on disk starts now, without vim.pack: its first call installs all that is
    -- missing, so it waits for the batch too.
    if #now > 0 then
      disk.hold()
    end
    first = async.loud(
      async.spawn(
        'pep first start',
        ---@async
        function()
          local d ---@type table?
          local installed = 0
          local ok, err = pcall(
            ---@async
            function()
              log.debug('first start', 'waiting for the UI with %d plugins', #wait)
              async.entered(M.ui_coming())
              -- After the UI has drawn once.
              async.tick()
              installing:with(
                ---@async
                function()
                  d = deferred --[[@as table]]
                  deferred = nil
                  log.debug('first start', 'UI up: install %s', d.plugins)
                  installed = install_all(d.plugins, ask_install(d.plugins, d.confirm), true)
                  handler.held = false
                end
              )
              start(d.plugins)
              log.debug('first start', 'done: %d plugins installed', installed)
            end
          )
          -- Even when it failed: pep.now() and pep.later() functions, and Done, still come.
          handler.held = false
          d = d or deferred
          if d and d.done then
            done(installed)
          end
          if not ok then
            error(err, 0)
          end
          return installed
        end
      ),
      'first start'
    )
  end

  local task = async.spawn(
    'pep start',
    ---@async
    function()
      local ok, installed = pcall(
        ---@async
        function()
          keep.seed()
          if #wait > 0 then
            -- On disk, but in a batch that waits: your colors need not.
            start_theme()
          end
          if #now > 0 then
            return install_all(now, ask_install(now, confirm))
          elseif #install == 0 and next(keep.kept) and not disk.idle() then
            -- None of yours to add: pep and its extensions still go to vim.pack.
            log.debug('activate', 'nothing of yours to add: pep itself to vim.pack')
            disk.add({})
          end
          return 0
        end
      )
      installing:release()
      if not ok then
        error(installed, 0)
      end
      start(now, respecced)
      log.debug('activate', 'started: %d plugins installed', installed)
      return installed
    end
  )
  return task, first, true
end

--- plan(), once no other batch installs.
---@async
---@param added pep.Plugin[]
---@param confirm? boolean
---@param respecced? pep.Plugin[]
---@return vim.async.Task now
---@return vim.async.Task? first
local function activate(added, confirm, respecced)
  installing:acquire()
  local ok, now, first, passed_on = pcall(plan, added, confirm, respecced)
  if not (ok and passed_on) then
    installing:release()
  end
  if not ok then
    error(now, 0)
  end
  return now, first
end

---@type vim.async.Task? the last registration started: setup() or an add()
local registering
-- One registration at a time, in the order they were asked for: an add() right after
-- setup() in init.lua waits while setup() still reads your spec files.
local in_turn = async.semaphore(1)

--- Read specs and register them in a task of their own, then activate what they added.
--- Specs given inline never yield, so setup() with no spec files has registered, and
--- loaded its `now` plugins, by the time it returns.
---@param name string
---@param read async fun(): pep.Plugin[], pep.Plugin[]? the added plugins, and the respecced
---@param after? fun(task: vim.async.Task, first?: vim.async.Task) with the tasks activate() started
local function register(name, read, after)
  -- Before the task: a require() meanwhile then says why it finds nothing.
  modules.set(M.opts.module ~= false)
  modules.registering = modules.registering + 1
  registering = async.spawn(
    'pep ' .. name,
    ---@async
    function()
      log.debug('register', '%s: waits its turn', name)
      in_turn:acquire()
      log.debug('register', '%s: reading specs', name)
      do
        local read_all = false
        local ok, err = pcall(
          ---@async
          function()
            local added, respecced = read()
            read_all = true
            log.debug('register', '%s: %d added, %d respecced; checking the graph', name, #added, #(respecced or {}))
            theme.pick()
            require('pep.graph').check(events.report)
            local task, first = activate(added, M.opts.confirm, respecced)
            if after then
              after(task, first)
            end
            -- Until the `now` plugins have started: what ready() and load() wait for.
            local started, err = async.pawait(task)
            if not started then
              error(err, 0)
            end
          end
        )
        log.debug('register', '%s: %s', name, ok and 'done' or ('failed: ' .. tostring(err)))
        modules.registering = modules.registering - 1
        in_turn:release()
        if not read_all then
          -- None of its specs has a record: a clean must not take them for dropped.
          spec.broke(name .. '()')
        end
        if not ok and err ~= 'closed' then
          events.report(('%s(): %s'):format(name, err), levels.ERROR)
        end
      end
    end
  )
end

--- Read your specs, install what is missing, and load what loads at startup.
---@param opts? pep.Opts
function M.setup(opts)
  if M.opts then
    vim.notify_once('pep.nvim has already been set up', levels.WARN)
    return
  end
  opts = type(opts) == 'table' and opts or {}
  M.opts = vim.tbl_deep_extend('force', M.default_opts, opts)
  -- Yours in place of the default, never merged with it: an empty list, or one with a key
  -- beside its items, would get the default `import` as well, and read lua/plugins too.
  if opts.specs ~= nil then
    M.opts.specs = opts.specs
  end
  if M.opts.debug == true then
    log.debug_on = true
  end
  log.debug(
    'setup',
    'setup() from %s; Neovim %s; started %s; UI coming %s',
    (caller() or {}).file or '?',
    tostring(vim.version()),
    tostring(vim.v.vim_did_enter == 1),
    tostring(M.ui_coming())
  )
  log.debug('setup', 'options %s', vim.tbl_extend('force', M.opts, { specs = '…' }))
  if _G.pep == nil then
    _G.pep = M
  end
  local wrong = validate(M.opts)
  -- Before anything else happens, so they see all of it.
  updates.start()
  local addons = M.opts.addons == true and M.default_opts.addons or M.opts.addons
  addon.start(type(addons) == 'table' and addons or {})
  disable_runtime(M.opts.disable_runtime)
  theme.start(M.opts.colorscheme)
  for _, msg in ipairs(wrong) do
    events.report(msg, levels.WARN)
  end
  build.timeout = M.opts.build_timeout * 1000
  freeze_startup()
  spec.dev_dir = M.opts.dev and vim.fs.normalize(M.opts.dev) or nil
  local origin = caller()
  register(
    'setup',
    ---@async
    function()
      log.debug('setup', 'keep: pep itself from %s', M.own_dir)
      keep.collect(M.own_dir, M.opts.self)
      local t = hrtime()
      local added, respecced = spec.register(keep.drop(spec.collect(M.opts.specs, origin)))
      log.debug('setup', 'specs: %d plugins registered in all', #state.list)
      phase('specs', t)
      return added, respecced
    end,
    function(task, first)
      if first and deferred then
        log.debug('setup', 'Done comes once the batch waiting for the UI has started')
        deferred.done = true
      else
        ---@param installed? integer
        task:on_complete(function(_, installed)
          done(installed)
        end)
      end
    end
  )
end

--- Add specs after setup(): they install, arm and load as setup()'s would.
---@param specs string|pep.Spec|(string|pep.Spec)[]
function M.add(specs)
  if not M.opts then
    return events.report('add(): call setup() first', levels.ERROR)
  end
  local origin = caller()
  log.debug('add', 'add() from %s', origin and origin.file or '?')
  register(
    'add',
    ---@async
    function()
      return spec.register(keep.drop(spec.collect({ specs }, origin)))
    end
  )
end

--- The registration last asked for, setup()'s or an add()'s: done once its specs are
--- read and registered and its `now` plugins have started. Await it in a task of yours;
--- `:completed()` says whether it is over.
---@return vim.async.Task
function M.ready()
  return registering or async.spawn('pep ready', function() end)
end

--- Install what your specs list and the disk lacks. A plugin whose install failed gets
--- another try, and then starts as it would have at startup: init, armed, loaded if it
--- loads now. One deleted this session gets its files back, and stays as it was. Takes
--- its turn with setup() and add(); the task it returns is also what ready() returns.
---@return vim.async.Task
function M.install()
  if not M.opts then
    events.report('install(): call setup() first', levels.ERROR)
    return async.spawn('pep install', function() end)
  end
  register(
    'install',
    ---@async
    function()
      -- A batch under way installs some of them.
      installing:acquire()
      installing:release()
      local failed, deleted = {}, {}
      for _, p in ipairs(state.list) do
        if p.state == 'failed' and p.failed_in == 'install' then
          failed[#failed + 1] = p
        elseif not p.path and not p.dir and p.state ~= 'disabled' and p.state ~= 'registered' then
          deleted[#deleted + 1] = p
        end
      end
      log.debug('install', 'install(): failed %s; deleted %s', failed, deleted)
      if #failed == 0 and #deleted == 0 then
        events.report('nothing to install')
        return {}
      end
      -- Its files only: the record is pending or loaded, and stays that way.
      if #deleted > 0 then
        installing:with(
          ---@async
          function()
            install_all(deleted, false)
          end
        )
      end
      for _, p in ipairs(failed) do
        p.err, p.failed_in = nil, nil
        state.set(p, 'registered')
      end
      return failed
    end
  )
  return registering --[[@as vim.async.Task]]
end

--- All vim.pack.get() tells of one plugin, of several, or of every one it has, without
--- holding the editor. Await the task it returns for the list: vim.pack's own, in the order
--- you asked; each plugin's is also its record's `got`.
---@param names? string|string[] default: every plugin vim.pack has
---@param opts? { offline?: boolean } offline = false: fetch each first; default true
---@return vim.async.Task<vim.pack.PlugData[]>
function M.get(names, opts)
  if type(names) == 'string' then
    names = { names }
  end
  return async.spawn(
    'pep get',
    ---@async
    function()
      local list, unknown, err = require('pep.disk').info(names, opts)
      if #unknown > 0 then
        events.report(('get(): vim.pack does not have %s'):format(table.concat(unknown, ', ')), levels.WARN)
      end
      if err then
        events.report(('get(): %s'):format(err), levels.ERROR)
      end
      return list or {}
    end
  )
end

--- Fetch these plugins, or all, and say which have updates, moving none: what `:Pep check`
--- does. Await the task it returns for what it found; pep.updates() keeps that.
---@param names? string|string[] default: every plugin
---@param opts? pep.CheckOpts
---@return vim.async.Task<pep.CheckResult>
function M.check(names, opts)
  if not M.opts then
    events.report('check(): call setup() first', levels.ERROR)
    return async.spawn('pep check', function() end)
  end
  if type(names) == 'string' then
    names = { names }
  end
  return updates.check(names, opts)
end

--- Turn a plugin that `cond` turned off back on, for this session: it starts as it would
--- have at startup, with the dependencies only it needs. One with `enabled = false` stays
--- off. Takes its turn with setup() and add(), and returns a task, as install() does.
---@param name string
---@return vim.async.Task
function M.enable(name)
  if not M.opts then
    events.report('enable(): call setup() first', levels.ERROR)
    return async.spawn('pep enable', function() end)
  end
  register('enable', function()
    local p = state.plugins[name]
    if not p then
      events.report(('enable(): no plugin `%s`'):format(name), levels.WARN)
      return {}
    elseif p.state ~= 'disabled' then
      return {}
    elseif p.reason ~= 'cond' and p.reason ~= 'unneeded' then
      events.report(('`%s` stays off: its spec says `enabled = false`'):format(name), levels.WARN, name)
      return {}
    end
    if p.reason == 'unneeded' then
      -- Asked for by name, so no longer only there for others.
      p.dep_only = nil
    end
    log.debug('enable', '%s: on for this session, was off: %s', name, p.reason)
    p.cond_override, p.reason = true, nil
    state.set(p, 'registered')
    return { p }
  end)
  return registering --[[@as vim.async.Task]]
end

--- Load a plugin by name, now: its dependencies first, waiting for a build if one runs,
--- and for setup() or add() to finish reading your spec files if they have not.
---@param name string
---@return boolean loaded
function M.load(name)
  log.debug('load', 'load(%s)', name)
  local task = async.spawn(
    'pep load() ' .. name,
    ---@async
    function()
      -- Not registered yet: setup() may still be reading your spec files. Only then, as a
      -- config calling load() runs inside that very registration.
      if not state.plugins[name] and registering then
        async.pawait(registering)
      end
      local p = state.plugins[name]
      if not p then
        events.report(('load(): no plugin `%s`'):format(name), levels.WARN)
        return false
      end
      local ok, loaded = async.pawait(loader.load(p, 'load', true))
      return ok and loaded == true
    end
  )
  -- The one place pep blocks: you asked, and want the answer now.
  local ok, loaded = async.block(task)
  log.debug('load', 'load(%s): %s', name, ok and loaded == true and 'loaded' or 'not loaded')
  return ok and loaded == true
end

--- The plugin's record, by name.
---@param name string
---@return pep.Plugin?
function M.plugin(name)
  return state.plugins[name]
end

--- Every plugin's record, in the order your specs declare them. pep's own list: read it,
--- do not change it.
---@return pep.Plugin[]
function M.plugins()
  return state.list
end

--- Turn an add-on on (true, or a table of options), off (false), or put yours in its place
--- (a module name, a function, or a table with `use`): as under `addons` in setup(), at
--- any time after it.
---@param name string
---@param value? pep.AddonValue default true
---@return boolean on
function M.addon(name, value)
  if not M.opts then
    events.report('addon(): call setup() first', levels.ERROR)
    return false
  end
  if value == nil then
    value = true
  end
  return addon.set(name, value)
end

M.now = handler.now
M.later = handler.later
M.now_if_args = handler.now_if_args
M.later_if_args = handler.later_if_args
M.on = events.on
M.updates = updates.updates

return M
