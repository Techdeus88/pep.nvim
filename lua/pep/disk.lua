-- vim.pack owns the disk: install, lockfile, update, delete. Every call pep makes to
-- vim.pack goes through here, one at a time and outside pep's tasks (async.pack), and
-- this is the only place that listens to PackChangedPre and PackChanged. Their handlers
-- update pep's state first and emit on the bus after, so subscribers see it settled.

local async = require('pep.async')
local events = require('pep.events')
local progress = require('pep.progress')
local state = require('pep.state')
local log = require('pep.log')

local api, uv = vim.api, vim.uv
local group = api.nvim_create_augroup('pep_disk', { clear = true })

local M = {}

-- Where vim.pack keeps plugins.
M.dir = vim.fs.joinpath(vim.fn.stdpath('data') --[[@as string]], 'site', 'pack', 'core', 'opt')

-- The first vim.pack call of a session reads the lockfile and installs what it lists,
-- with vim.pack's own confirm prompt. Only pep's add() may be that call.
local synced = false
-- Set while add() runs: builds of what it installs start once it returns, since a
-- plugin's own code may need what its build makes.
local adding = false
---@type pep.Plugin[]
local queue = {}
-- Set while a batch installs whose plugins are each reported as they are done.
local each = false
-- Those whose install failed in the add() under way, with what git said. vim.pack takes
-- what its lockfile lists for installed before it has tried: it fires PackChanged for one
-- that failed, and leaves a half-made checkout on disk without a word.
---@type table<string, string>
local failing = {}
-- Those pep has vim.pack drop for that. Their events are about nothing you have.
---@type table<string, true>
local dropping = {}
-- Specs the first vim.pack call takes along: set by hold() while a batch waits for the
-- UI, so that batch makes the first call.
---@type table[]?
local held
-- The lockfile's entries for plugins not on disk at vim.pack's first call, which installs
-- them. It forgets the entry of one it could not install, so that is put back after each
-- vim.pack call, and the next start installs it at the commit it records. Until vim.pack
-- installs it.
---@type table<string, table>
local pins = {}
-- One first call: an add() that comes while it is made waits, and is then one like any other.
local first_call = async.semaphore(1)

--- Where a plugin is, or will be once installed.
---@param p pep.Plugin
---@return string
function M.path_of(p)
  return p.dir or vim.fs.joinpath(M.dir, p.name)
end

--- Whether pep keeps `name` itself: pep or one of its extensions.
---@param name string
---@return boolean
local function kept(name)
  local keep = package.loaded['pep.keep']
  return keep ~= nil and keep.kept[name] ~= nil
end

--- Whether vim.pack can be called now: pep has made the first call, and none runs.
---@return boolean
function M.idle()
  return synced and async.pack_busy == 0
end

--- Whether a vim.pack call is running now, or waiting its turn.
---@return boolean
function M.busy()
  return async.pack_busy > 0
end

-- What vim.pack says ---------------------------------------------------------

-- vim.pack prints through vim.api.nvim_echo and vim.notify. While it is at work both are
-- wrapped, if someone answers `Said`, something may show it on screen (events.screen), or
-- the call is one of pep's own, which says nothing. What it says goes to whoever answers.
-- When they leave it, it is printed as ever, unless it is on screen already.

---@class pep.Said something vim.pack was about to print
---@field kind 'progress'|'notice'
---@field msg string without its `vim.pack: `
---@field level integer vim.log.levels
---@field source 'vim.pack'|'git' git: what git warned with, which vim.pack passes on
---@field status? 'running'|'success' a progress, from here on
---@field percent? integer
---@field title? string `Installing plugins` of `Installing plugins (3/9) - name`
---@field done? integer
---@field total? integer
---@field name? string the plugin that just ended

-- vim.pack gives a progress message's id back with the next one. Neovim takes a text it
-- has not seen as a new message, but refuses a number, so this is safe whoever prints that.
local said_id = 'vim.pack'
local listening, muted = 0, 0
local unwrap ---@type fun()?

--- vim.pack is done applying updates, however that went and whoever asked: what is still
--- updating then failed, since it gets PackChangedPre and never PackChanged.
---@param text string
---@param status string
local function settle(text, status)
  if status == 'running' or not text:find('^Applying updates') then
    return
  end
  for _, p in ipairs(state.list) do
    if p.activity == 'updating' then
      log.debug('disk', '%s: still updating when vim.pack was done: failed', p.name)
      state.activity(p, nil)
    end
  end
end

local function wrap()
  local echo, notify = api.nvim_echo, vim.notify
  -- A notifier set up meanwhile may have kept these, and go on calling them.
  local on = true

  local function on_echo(chunks, history, o)
    if not on or type(o) ~= 'table' or o.source ~= 'vim.pack' then
      return echo(chunks, history, o)
    elseif muted > 0 then
      return o.id or said_id
    end
    local text = table.concat(vim.tbl_map(function(c)
      return c[1]
    end, chunks))
    local title, done, total, name = text:match('^(.-) %((%d+)/(%d+)%)%s*%-?%s*(.*)$')
    local taken = events.hand('Said', {
      kind = 'progress',
      msg = text,
      level = vim.log.levels.INFO,
      source = 'vim.pack',
      status = o.status == 'running' and 'running' or 'success',
      percent = o.percent,
      title = title or text,
      done = tonumber(done),
      total = tonumber(total),
      name = name ~= '' and name or nil,
    })
    if not taken and not events.on_screen() then
      return echo(chunks, history, o)
    end
    -- Not printed, so the Progress autocmd that would say so never comes.
    settle(text, o.status)
    return o.id or said_id
  end

  local function on_notify(msg, level, o)
    local own = type(msg) == 'string' and msg:match('^vim%.pack: (.*)$')
    if not on or type(msg) ~= 'string' then
      return notify(msg, level, o)
    elseif not own then
      -- Git's words come as git wrote them: only who calls tells them apart.
      local caller = debug.getinfo(2, 'S')
      if not (caller and caller.source:find('vim[/\\]pack%.lua$')) then
        return notify(msg, level, o)
      end
    end
    if muted > 0 then
      return
    end
    local taken = events.hand('Said', {
      kind = 'notice',
      msg = own or msg,
      level = level or vim.log.levels.INFO,
      source = own and 'vim.pack' or 'git',
    })
    if taken then
      return
    elseif not events.on_screen() then
      return notify(msg, level, o)
    elseif (level or 0) >= vim.log.levels.WARN then
      -- Nobody took it, so it is not told otherwise.
      events.report(own or msg, level, nil, { source = own and 'vim.pack' or 'git' })
    end
  end

  api.nvim_echo, vim.notify = on_echo, on_notify
  return function()
    on = false
    -- A replacement made meanwhile stays, such as a notifier plugin's.
    if api.nvim_echo == on_echo then
      api.nvim_echo = echo
    end
    if vim.notify == on_notify then
      vim.notify = notify
    end
  end
end

--- Listen to what vim.pack says until the returned function is called. Calls can nest.
---@param mute? boolean it reaches nobody
---@return fun() release
local function listen(mute)
  if not mute and not events.answered('Said') and not events.has_screen() then
    return function() end
  end
  listening, muted = listening + 1, muted + (mute and 1 or 0)
  unwrap = unwrap or wrap()
  return function()
    listening, muted = listening - 1, muted - (mute and 1 or 0)
    if listening == 0 and unwrap then
      unwrap()
      unwrap = nil
    end
  end
end

-- Its review tab applies updates and deletes plugins after the call that opened it is over.
api.nvim_create_autocmd('FileType', {
  group = group,
  pattern = 'nvim-pack',
  callback = function(ev)
    local release = listen()
    api.nvim_create_autocmd('BufWipeout', {
      group = group,
      buffer = ev.buf,
      once = true,
      callback = vim.schedule_wrap(release),
    })
  end,
})

-- Calls ---------------------------------------------------------------------

--- A vim.pack call, framed by PackOpPre and PackOp, with git's progress on each row.
---@async
---@param op 'add'|'update'|'del'|'get'
---@param names? string[]
---@param fn function
---@return boolean ok, any result
local function call(op, names, fn, ...)
  log.debug('disk', '%s %s', op, names and table.concat(names, ', ') or '(all)')
  if op ~= 'add' and not synced then
    log.debug('disk', '%s refused: vim.pack is not set up yet', op)
    return false,
      (held or adding) and 'plugins are still installing: try again once they are in'
        or 'vim.pack is not set up yet: pep has not added plugins this session'
  end
  if events.has('PackOpPre') then
    events.emit('PackOpPre', { op = op, names = names })
  end
  local start = uv.hrtime()
  local watch = op ~= 'del'
  local ok, res = async.pack(function(...)
    local release = listen()
    -- Its git commands report how far they are, on each plugin's row.
    local restore = watch
      and progress.watch(function(p, ms, why)
        failing[p.name] = why
        if ms and each then
          vim.schedule(function()
            events.report(('installed %s · in %.1fs'):format(p.name, ms / 1000), nil, p.name)
          end)
        end
      end)
    local r = vim.F.pack_len(pcall(fn, ...))
    if restore then
      restore()
    end
    -- What it says last, it has scheduled.
    vim.schedule(release)
    if not r[1] then
      error(r[2], 0)
    end
    return unpack(r, 2, r.n)
  end, ...)
  log.debug('disk', '%s %s in %.1fms', op, ok and 'done' or ('failed: ' .. tostring(res)), (uv.hrtime() - start) / 1e6)
  if next(pins) then
    M.repin()
  end
  if events.has('PackOp') then
    local err = not ok and tostring(res) or nil
    events.emit('PackOp', { op = op, names = names, ok = ok, ms = (uv.hrtime() - start) / 1e6, err = err })
  end
  return ok, res
end

--- A vim.pack call pep makes for itself: no events, no progress on a row, and nothing
--- vim.pack says reaches you.
---@async
---@param fn function
---@return boolean ok, any result
function M.quiet(fn, ...)
  return async.pack(function(...)
    local release = listen(true)
    local r = vim.F.pack_len(pcall(fn, ...))
    vim.schedule(release)
    if not r[1] then
      error(r[2], 0)
    end
    return unpack(r, 2, r.n)
  end, ...)
end

--- A copy of `v` that Neovim's API can convert. vim.pack sends each spec through
--- autocmd event data, which refuses a table with both list items and named fields
--- (a lazy-style key such as { 'gx', fn, desc = '...' }), cycles and userdata. Such a
--- table keeps its list items under "1", "2", ...; what cannot cross becomes text.
---@param v any
---@param seen? table<table, true>
---@return any
function M.portable(v, seen)
  local t = type(v)
  if t == 'userdata' or t == 'thread' then
    return tostring(v)
  elseif t ~= 'table' then
    return v
  end
  seen = seen or {}
  if seen[v] then
    return '<cycle>'
  end
  seen[v] = true
  local list, dict = true, true
  for k in pairs(v) do
    list = list and type(k) == 'number' and k >= 1 and k % 1 == 0
    dict = dict and type(k) == 'string'
  end
  local out = {}
  for k, x in pairs(v) do
    local tx = type(x)
    if tx == 'table' then
      x = M.portable(x, seen)
    elseif tx == 'userdata' or tx == 'thread' then
      x = tostring(x)
    end
    out[(list or dict) and k or tostring(k)] = x
  end
  seen[v] = nil
  return out
end

-- lockfile ------------------------------------------------------------------

--- vim.pack's lockfile: the 'packlockfile' option, or the fixed path of Neovim 0.12.
---@return string
function M.lockfile()
  if vim.fn.exists('+packlockfile') == 1 then
    return vim.go.packlockfile
  end
  return vim.fs.joinpath(vim.fn.stdpath('config') --[[@as string]], 'nvim-pack-lock.json')
end

---@async
---@param path string
---@return table?
local function read_json(path)
  local text = async.read(path)
  if not text then
    return
  end
  local ok, res = pcall(vim.json.decode, text)
  return ok and type(res) == 'table' and res or nil
end

--- The commit the lockfile records for each plugin.
---@async
---@return table<string, string>
function M.locked()
  local lock = read_json(M.lockfile())
  local res = {}
  for name, l in pairs(lock and type(lock.plugins) == 'table' and lock.plugins or {}) do
    res[name] = type(l) == 'table' and l.rev or nil
  end
  return res
end

--- Plugins the lockfile lists that are not on disk. The first vim.pack.add of a
--- session installs these, whatever it was asked to add.
---@async
---@return string[]
function M.locked_missing()
  local lock = read_json(M.lockfile())
  local res = {}
  for name in pairs(lock and type(lock.plugins) == 'table' and lock.plugins or {}) do
    if not uv.fs_stat(vim.fs.joinpath(M.dir, name)) then
      res[#res + 1] = name
    end
  end
  table.sort(res)
  return res
end

--- Give plugins that are not installed yet the commit lazy-lock.json records, by
--- writing it to vim.pack's lockfile, which the first vim.pack.add installs from.
--- A plugin on disk or in the lockfile already is left alone.
---@async
---@param plugins pep.Plugin[]
---@return string[] names taken from lazy-lock.json
function M.import_lazy_lock(plugins)
  local path = vim.fs.joinpath(vim.fn.stdpath('config') --[[@as string]], 'lazy-lock.json')
  if synced or not async.stat(path) then
    return {}
  end
  local file = M.lockfile()
  local lazy, lock = read_json(path) or {}, read_json(file) or {}
  if type(lock.plugins) ~= 'table' then
    lock.plugins = {}
  end
  local names = {}
  for _, p in ipairs(plugins) do
    local l = lazy[p.name]
    local commit = type(l) == 'table' and l.commit
    if
      not p.dir
      and type(commit) == 'string'
      and commit:find('^%x+$')
      and lock.plugins[p.name] == nil
      and not uv.fs_stat(vim.fs.joinpath(M.dir, p.name))
    then
      lock.plugins[p.name] = { src = p.src, rev = commit }
      names[#names + 1] = p.name
    end
  end
  if #names > 0 then
    log.debug('disk', 'lazy-lock.json pins %s', names)
    async.write(file, vim.json.encode(lock, { indent = '  ', sort_keys = true }) .. '\n')
  end
  return names
end

---@async
---@param lock table
local function write_lock(lock)
  local file = M.lockfile()
  log.debug('disk', 'write the lockfile, %d plugins', vim.tbl_count(lock.plugins or {}))
  vim.fn.mkdir(vim.fs.dirname(file), 'p')
  async.write(file, vim.json.encode(lock, { indent = '  ', sort_keys = true }) .. '\n')
end

--- Put back what pins holds, for those the lockfile lacks.
---@async
function M.repin()
  local lock = read_json(M.lockfile()) or {}
  if type(lock.plugins) ~= 'table' then
    lock.plugins = {}
  end
  local changed = false
  for name, l in pairs(pins) do
    if lock.plugins[name] == nil then
      lock.plugins[name], changed = l, true
    end
  end
  if changed then
    write_lock(lock)
  end
end

--- Remember what the lockfile says of the plugins it lists that are not on disk.
---@async
---@return table<string, table> locked
local function pin_missing()
  local lock = read_json(M.lockfile())
  for name, l in pairs(lock and type(lock.plugins) == 'table' and lock.plugins or {}) do
    if type(l) == 'table' and type(l.rev) == 'string' and not uv.fs_stat(vim.fs.joinpath(M.dir, name)) then
      pins[name] = l
    end
  end
  log.debug('disk', 'missing, and in the lockfile: %s', vim.tbl_keys(pins))
  return vim.deepcopy(pins)
end

--- Say which plugins did not get the lockfile's commit. vim.pack tries one again that did
--- not download, but has forgotten its entry by then: it installs what the spec names, and
--- records that.
---@async
---@param locked table<string, table> from pin_missing()
local function tell_moved(locked)
  if not next(locked) then
    return
  end
  local now = M.locked()
  for name, l in vim.spairs(locked) do
    if now[name] and now[name] ~= l.rev then
      local msg = '`%s` is at %s, not at the %s your lockfile had: its first download failed, and vim.pack tried again '
        .. 'without it. The lockfile has the new one'
      events.report(msg:format(name, now[name]:sub(1, 7), l.rev:sub(1, 7)), vim.log.levels.WARN, name)
    end
  end
end

--- Have vim.pack drop the half-made checkouts it takes for installed.
---@async
---@return string[] dropped
local function drop_halves()
  local names = vim.tbl_filter(function(name)
    return uv.fs_stat(vim.fs.joinpath(M.dir, name)) ~= nil
  end, vim.tbl_keys(failing))
  if #names > 0 then
    table.sort(names)
    log.debug('disk', 'half installed, dropped: %s', names)
    for _, name in ipairs(names) do
      dropping[name] = true
    end
    M.quiet(vim.pack.del, names, { force = true })
    dropping = {}
    M.repin()
  end
  return names
end

-- add -----------------------------------------------------------------------

--- Keep the first vim.pack call for a batch that waits for the UI: until it comes, what
--- adds before it is on disk, and only its specs are kept for that call.
function M.hold()
  if not synced then
    log.debug('disk', "hold: vim.pack's first call waits for the batch waiting for the UI")
    held = held or {}
  end
end

---@async
---@param plugins pep.Plugin[]
---@param confirm? boolean|'no'
---@param release? boolean
---@return pep.Plugin[] failed
local function add(plugins, confirm, release)
  -- Only vim.pack's own fields: it deep-copies every spec, and `data` holds functions.
  local specs, names = {}, {}
  for _, p in ipairs(plugins) do
    if p.dir then
      local stat = uv.fs_stat(p.dir)
      p.path = stat and stat.type == 'directory' and p.dir or nil
    else
      -- With its pep fields in `data`, so vim.pack.get() and PackChanged carry them too.
      specs[#specs + 1] = { src = p.src, name = p.name, version = p.version, data = M.portable(p.data) }
      names[#names + 1] = p.name
    end
  end
  -- Before a batch that waits for the UI: what is on disk needs no vim.pack to start.
  local hold = held ~= nil and not release and not synced
  for _, s in ipairs(hold and specs or {}) do
    hold = hold and uv.fs_stat(vim.fs.joinpath(M.dir, s.name)) ~= nil
  end
  local err
  local locked ---@type table<string, table>?
  local halves = {} ---@type string[]
  log.debug(
    'disk',
    'add %s: %s',
    plugins,
    hold and 'on disk, held for the first call' or not synced and "vim.pack's first call" or 'vim.pack.add'
  )
  if hold then
    vim.list_extend(held --[[@as table[] ]], specs)
    for _, p in ipairs(plugins) do
      if not p.dir then
        p.path = vim.fs.joinpath(M.dir, p.name)
      end
    end
  elseif not synced then
    if held then
      specs, held = vim.list_extend(held, specs), nil
    end
    -- pep and its extensions go with the first: vim.pack then tracks them, unannounced.
    local keep = package.loaded['pep.keep']
    for _, s in ipairs(keep and keep.specs() or {}) do
      specs[#specs + 1] = s
    end
    locked = pin_missing()
  end
  if not hold and (#specs > 0 or not synced) then
    adding, each, failing = true, release == true, {}
    local ok
    ok, err = call('add', names, function()
      -- A no pep already got: vim.pack's prompt gets it too, and takes its own way out.
      local prompt = rawget(vim.fn, 'confirm')
      if confirm == 'no' then
        ---@diagnostic disable-next-line: duplicate-set-field
        vim.fn.confirm = function()
          return 2
        end
      end
      local r = vim.F.pack_len(pcall(vim.pack.add, specs, {
        confirm = confirm == 'no' or confirm --[[@as boolean?]],
        load = function(d)
          local p = state.plugins[d.spec.name]
          log.debug('disk', 'vim.pack has %s at %s', d.spec.name, d.path)
          if p and not p.dir then
            p.path = d.path
          end
        end,
      }))
      -- Back to how it was: absent, so vim.fn makes it again, or what a test or you set.
      rawset(vim.fn, 'confirm', prompt)
      synced = true
      if not r[1] then
        error(r[2], 0)
      end
    end)
    adding, each = false, false
    err = not ok and err or nil
    halves = drop_halves()
    if locked then
      tell_moved(locked)
    end
  end

  local failed, rerun = {}, {} ---@type pep.Plugin[], pep.Plugin[]
  for _, p in ipairs(plugins) do
    if p.activity == 'installing' then
      state.activity(p, nil)
    end
    -- vim.pack deletes what it fails to install: a path set before the call may be gone.
    -- Looked at only after an error, so a normal start pays nothing.
    if (err or #halves > 0) and p.path and not p.dir and not uv.fs_stat(p.path) then
      log.debug('disk', '%s: gone from disk after vim.pack failed', p.name)
      p.path, p.rev = nil, nil
    end
    -- vim.pack skips the load callback for a plugin it already added this session.
    if not p.path and not p.dir then
      local path = vim.fs.joinpath(M.dir, p.name)
      p.path = uv.fs_stat(path) and path or nil
    end
    if not p.path then
      failed[#failed + 1] = p
    elseif p.data.build and require('pep.build').interrupted(p) then
      -- Its last build was cut off by quitting: again once the UI is up.
      rerun[#rerun + 1] = p
    end
  end
  if #failed > 0 then
    local list = vim.tbl_map(function(p)
      return p.name
    end, failed)
    local lines = { ('not installed: %s'):format(table.concat(list, ', ')) }
    for _, name in ipairs(halves) do
      lines[#lines + 1] = ('`%s`:\n%s'):format(name, failing[name])
    end
    if err then
      -- Git's words for each plugin, without where in vim.pack they were raised.
      local said = tostring(err):gsub('[^\n]-pack%.lua:%d+: ', ''):gsub('^vim%.pack:%s+', '')
      lines[#lines + 1] = vim.trim(said)
    end
    events.report(table.concat(lines, '\n'), vim.log.levels.ERROR)
  end

  local build = require('pep.build')
  local q = queue
  queue = {}
  log.debug('disk', 'add done: failed %s; builds %s; reruns of cut-off builds %s', failed, q, rerun)
  for _, p in ipairs(q) do
    build.start(p)
  end
  for _, p in ipairs(rerun) do
    build.start(p, { when_ui = true })
  end
  return failed
end

--- Hand plugins to vim.pack: it installs what is missing and tracks them all. Nothing is
--- loaded: vim.pack only tells pep where each one is. The first call also hands over pep
--- and its extensions, and installs what the lockfile lists.
---@async
---@param plugins pep.Plugin[]
---@param confirm? boolean|'no' ask before installing, vim.pack's prompt; 'no': answered, with no
---@param release? boolean the batch hold() kept the first call for: each is reported as it installs
---@return pep.Plugin[] failed not on disk afterwards
function M.add(plugins, confirm, release)
  if synced then
    return add(plugins, confirm, release)
  end
  return first_call:with(
    ---@async
    function()
      return add(plugins, confirm, release)
    end
  )
end

-- update --------------------------------------------------------------------

--- The names of the plugins a kind of change reached while `fn` ran, in order.
---@async
---@param kind 'update'|'delete'
---@param fn async fun(): boolean, any
---@return string[] reached, boolean ok, any err
local function reaching(kind, fn)
  local reached = {}
  local off = events.on('Pack', function(d)
    if d.kind == kind then
      reached[#reached + 1] = d.name
    end
  end)
  local ok, res = fn()
  off()
  return reached, ok, res
end

---@param names string[]
---@param reached string[]
---@return string[] those of `names` not in `reached`
local function missed(names, reached)
  return vim.tbl_filter(function(name)
    return not vim.list_contains(reached, name)
  end, names)
end

local log_file = vim.fs.joinpath(vim.fn.stdpath('log') --[[@as string]], 'nvim-pack.log')

---@return integer
local function log_size()
  local stat = uv.fs_stat(log_file)
  return stat and stat.size or 0
end

--- The plugins a forced update could not move. vim.pack returns fine and says so only in
--- its log: under `# Error`, in what it appended after byte `from`.
---@param from integer
---@return string[]
local function update_errors(from)
  local f = io.open(log_file, 'rb')
  if not f then
    return {}
  end
  f:seek('set', from)
  local text = f:read('*a') or ''
  f:close()
  local names, section = {}, nil
  for line in vim.gsplit(text, '\n', { plain = true }) do
    if line:find('^# ') or line:find('^=') then
      section = line:match('^# (%S+)')
    elseif section == 'Error' then
      names[#names + 1] = line:match('^## (%S+)')
    end
  end
  return names
end

-- vim.pack holds Neovim while it updates. Four plugins hold it hardly longer than one.
local batch = 4

--- Apply an update and say how it ended. Offline it goes a batch at a time, and lets the
--- editor run between them.
---@async
---@param asked string[] the plugins it is about
---@param names? string[] as given to M.update
---@param all? string[] what vim.pack gets
---@param opts vim.pack.keyset.update
---@return boolean ok, any err of the first call that failed
local function apply(asked, names, all, opts)
  local start, logged = uv.hrtime(), log_size()
  local updated, failed = {}, {}
  local pending = opts.offline and all or nil
  local first_ok, first_err = true, nil
  log.debug('disk', 'apply updates to %s%s', asked, opts.offline and ', offline, in batches' or '')
  events.emit('Updating', { names = asked })
  local from = 1
  repeat
    local last = from + batch - 1
    local these = pending and vim.list_slice(pending, from, last) or all
    local reached, ok, err = reaching(
      'update',
      ---@async
      function()
        return call('update', pending and these or names, vim.pack.update, these, opts)
      end
    )
    vim.list_extend(updated, reached)
    if not ok then
      first_ok, first_err = first_ok and false, first_err or err
      -- Without names a plugin with nothing new is not a failure; with them, it is.
      vim.list_extend(failed, names and missed(these or {}, reached) or {})
      if pending then
        events.report(('update failed: %s'):format(err), vim.log.levels.ERROR)
      end
    end
    local more = pending and last < #pending
    if more then
      if events.has('Progress') then
        events.emit('Progress', { title = 'Applying updates', done = last, total = #pending, status = 'running' })
      end
      async.tick()
    end
    from = last + 1
  until not more

  for _, name in ipairs(update_errors(logged)) do
    if not vim.list_contains(failed, name) then
      failed[#failed + 1] = name
    end
  end
  log.debug('disk', 'apply done: updated %s; failed %s', updated, failed)
  local restart = vim.iter(updated):any(function(name)
    local p = state.plugins[name]
    return p ~= nil and p.state == 'loaded'
  end)
  local d = {
    names = asked,
    updated = updated,
    failed = failed,
    total = names and #names or #updated + #failed,
    ms = (uv.hrtime() - start) / 1e6,
    restart = restart,
  }
  events.emit('Updated', d)
  events.report(require('pep.ops').summary('update', d))
  return first_ok, first_err
end

--- Every plugin vim.pack has, less what pep keeps itself.
---@async
---@param names? string[]
---@return string[]? nil: every one
local function without_kept(names)
  local keep = package.loaded['pep.keep']
  if not (keep and next(keep.kept)) then
    return names
  end
  local all = names
  if not all then
    local ok, list = call('get', nil, vim.pack.get, nil, { info = false })
    all = ok and vim.tbl_map(function(d)
      return d.spec.name
    end, list) or nil
  end
  return all and vim.tbl_filter(function(name)
    return not kept(name)
  end, all)
end

--- vim.pack.update through pep, so the bus sees it. One that applies without the review
--- tab is framed by Updating and Updated, and says how it ended; a review tab and a
--- restore from the lockfile are not. While a check fetches a repo it updates, it waits
--- for that fetch on the repo's lock.
---@async
---@param names? string[]
---@param opts? vim.pack.keyset.update
---@return boolean ok, any err
function M.update(names, opts)
  opts = opts or {}
  log.debug('disk', 'update %s with %s', names or '(all)', opts)
  local all = without_kept(names)
  local repos = all or vim.tbl_map(function(p)
    return p.name
  end, state.list)
  return async.with_repos(
    repos,
    ---@async
    function()
      if not opts.force or opts.target == 'lockfile' then
        return call('update', names, vim.pack.update, all, opts)
      end
      local asked = names
        or vim.tbl_map(
          function(p)
            return p.name
          end,
          vim.tbl_filter(function(p)
            return p.path ~= nil and not p.dir
          end, state.list)
        )
      return apply(asked, names, all, opts)
    end
  )
end

-- del, get ------------------------------------------------------------------

--- The record vim.pack's change is about. A clone left from before a plugin became
--- local is not that plugin.
---@param name string
---@return pep.Plugin?
local function record(name)
  local p = state.plugins[name]
  return p and not p.dir and p or nil
end

-- How long a delete or a get waits for a screen that shows it to be drawn, in ms: vim.pack
-- holds Neovim from its first plugin to its last, so nothing is drawn meanwhile.
local drawn = 50

--- vim.pack.del through pep. vim.pack fires PackChangedPre for every plugin named but
--- PackChanged only for those it deleted, so the rest stop "deleting" here.
---@async
---@param names string[]
---@param opts? vim.pack.keyset.del
---@return boolean ok, any err
function M.del(names, opts)
  log.debug('disk', 'del %s', names)
  local start = uv.hrtime()
  events.emit('Deleting', { names = names })
  local deleted, ok, res = reaching(
    'delete',
    ---@async
    function()
      return async.with_repos(
        names,
        ---@async
        function()
          if synced and events.on_screen() then
            for _, name in ipairs(names) do
              local p = record(name)
              if p and p.path then
                state.activity(p, 'deleting')
              end
            end
            async.sleep(drawn)
          end
          return call('del', names, vim.pack.del, names, opts)
        end
      )
    end
  )
  for _, name in ipairs(names) do
    local p = state.plugins[name]
    if p and p.activity == 'deleting' then
      state.activity(p, nil)
    end
  end
  local d = { names = names, deleted = deleted, failed = missed(names, deleted), ms = (uv.hrtime() - start) / 1e6 }
  events.emit('Deleted', d)
  if #deleted > 0 then
    events.report(require('pep.ops').summary('delete', d))
  end
  return ok, res
end

--- vim.pack.get through pep.
---@async
---@param names? string[]
---@param opts? vim.pack.keyset.get
---@return boolean ok, vim.pack.PlugData[]|string result
function M.get(names, opts)
  return call('get', names, vim.pack.get, names, opts)
end

-- vim.pack holds Neovim while it asks git, some 90 ms for this many plugins.
local asks = 8

--- All vim.pack.get has to tell of these plugins, or of every one it has: besides what it
--- lists, their branches, tags and manifest, and where an update would take them. A few at
--- a time, so the editor runs in between; each is `getting` until its own is in, which its
--- record then keeps as `got`.
---@async
---@param names? string[]
---@param opts? { offline?: boolean } offline = false: fetch each first; default true
---@return vim.pack.PlugData[]? list in the order of `names`; nil: vim.pack could not say
---@return string[] unknown those of `names` vim.pack does not have
---@return string? err
function M.info(names, opts)
  local ok, have = M.get(nil, { info = false })
  if not ok then
    return nil, {}, tostring(have)
  end
  ---@cast have vim.pack.PlugData[]
  local on_disk, all = {}, {} ---@type table<string, true>, string[]
  for _, d in ipairs(have) do
    on_disk[d.spec.name] = true
    all[#all + 1] = d.spec.name
  end
  local known, unknown, seen = {}, {}, {} ---@type string[], string[], table<string, true>
  for _, name in ipairs(names or all) do
    if not seen[name] then
      seen[name] = true
      table.insert(on_disk[name] and known or unknown, name)
    end
  end

  local marked = {} ---@type table<string, pep.Plugin>
  for _, name in ipairs(known) do
    local p = record(name)
    if p and p.path and not p.activity then
      marked[name] = p
      state.activity(p, 'getting')
    end
  end
  ---@param name string
  local function over(name)
    local p = marked[name]
    if p and p.activity == 'getting' then
      state.activity(p, nil)
    end
  end
  if next(marked) and events.on_screen() then
    async.sleep(drawn)
  end

  local list, err = {}, nil ---@type vim.pack.PlugData[], string?
  for from = 1, #known, asks do
    local these = vim.list_slice(known, from, math.min(from + asks - 1, #known))
    local got, res = async.with_repos(
      these,
      ---@async
      function()
        return M.get(these, { offline = not (opts and opts.offline == false) })
      end
    )
    if got then
      for _, d in
        ipairs(res --[[@as vim.pack.PlugData[] ]])
      do
        list[#list + 1] = d
        local p = record(d.spec.name)
        if p then
          p.got = d
        end
      end
    else
      err = err or tostring(res)
    end
    for _, name in ipairs(these) do
      over(name)
    end
    async.tick()
  end
  return list, unknown, err
end

--- Whether `path` is pep's own folder, links resolved: a clean never deletes it.
---@param path string
---@return boolean
local function is_own(path)
  local pep = package.loaded['pep']
  local own = pep and pep.own_dir
  if not own then
    return false
  end
  return (uv.fs_realpath(path) or path) == (uv.fs_realpath(own) or own)
end

---@class pep.Orphan a plugin vim.pack has on disk that no spec names
---@field name string
---@field src string
---@field path string
---@field rev? string

--- Plugins vim.pack has on disk that no spec of this session names: what a clean deletes.
--- None while a spec file is broken: it may name them, and nobody can tell which.
---@async
---@return pep.Orphan[]
---@return string[] broken the spec files that are
function M.orphans()
  local broken = vim.list_slice(require('pep.spec').broken)
  if #broken > 0 then
    log.debug('disk', 'orphans: not told, broken: %s', broken)
    return {}, broken
  end
  local ok, list = M.get(nil, { info = false })
  local res = {}
  for _, d in ipairs(ok and type(list) == 'table' and list or {}) do
    if not d.active and not state.plugins[d.spec.name] and not kept(d.spec.name) and not is_own(d.path) then
      res[#res + 1] = { name = d.spec.name, src = d.spec.src, path = d.path, rev = d.rev }
    end
  end
  log.debug(
    'disk',
    'orphans: %s',
    vim.tbl_map(function(o)
      return o.name
    end, res)
  )
  return res, {}
end

-- rev -----------------------------------------------------------------------

--- The commit a ref names in the git dir: its loose ref file, else packed-refs.
---@param git string the .git directory
---@param ref string such as refs/heads/main
---@return string?
local function resolve_ref(git, ref)
  local f = io.open(vim.fs.joinpath(git, ref))
  if f then
    local line = f:read('*l') or ''
    f:close()
    if line:match('^%x+$') then
      return line
    end
  end
  f = io.open(vim.fs.joinpath(git, 'packed-refs'))
  if not f then
    return nil
  end
  for line in f:lines() do
    local sha, name = line:match('^(%x+) (.+)$')
    if name == ref then
      f:close()
      return sha
    end
  end
  f:close()
  return nil
end

--- The plugin's checked-out commit, read from `.git/HEAD` once and kept until it changes.
---@param p pep.Plugin
---@return string?
function M.rev(p)
  if p.rev == nil and p.path then
    local git = vim.fs.joinpath(p.path, '.git')
    local f = io.open(vim.fs.joinpath(git, 'HEAD'))
    if f then
      local line = f:read('*l') or ''
      f:close()
      local ref = line:match('^ref: (.+)$')
      p.rev = ref and resolve_ref(git, ref) or line:match('^%x+$')
    end
  end
  return p.rev
end

-- The only PackChangedPre and PackChanged handlers --------------------------

local activities = { install = 'installing', update = 'updating', delete = 'deleting' }

---@param d vim.event.packchanged.data
---@param p? pep.Plugin
local function payload(d, p)
  return { kind = d.kind, name = d.spec.name, plugin = p, spec = d.spec, path = d.path }
end

api.nvim_create_autocmd('PackChangedPre', {
  group = group,
  callback = function(ev)
    local d = ev.data
    log.debug('disk', 'PackChangedPre %s %s', d.kind, d.spec.name)
    -- What pep keeps itself changes unannounced.
    if kept(d.spec.name) or dropping[d.spec.name] then
      return
    end
    local p = record(d.spec.name)
    if p then
      state.activity(p, activities[d.kind])
    end
    if events.has('PackPre') then
      events.emit('PackPre', payload(d, p))
    end
  end,
})

-- vim.pack reports each plugin as it ends, and holds PackChanged for the whole batch:
-- from its report on, a plugin is done installing, and leaves `installing` for its row.
events.on('Progress', function(d)
  local p = adding and d.name and d.title and d.title:find('^Installing') and state.plugins[d.name]
  if p and p.activity == 'installing' then
    state.activity(p, nil)
  end
end)

-- vim.pack says it is done applying a tick late, after its last PackChanged.
api.nvim_create_autocmd('Progress', {
  group = group,
  pattern = 'vim.pack',
  callback = function(ev)
    local d = ev.data
    local text = type(d.text) == 'table' and table.concat(d.text, '\n') or tostring(d.text)
    settle(text, d.status)
  end,
})

api.nvim_create_autocmd('PackChanged', {
  group = group,
  callback = function(ev)
    local d = ev.data
    log.debug('disk', 'PackChanged %s %s at %s', d.kind, d.spec.name, d.path)
    if d.kind == 'install' then
      if failing[d.spec.name] or not uv.fs_stat(d.path) then
        log.debug('disk', '%s: it did not install, whatever vim.pack says', d.spec.name)
        return
      end
      -- vim.pack has its own lockfile entry for it now.
      pins[d.spec.name] = nil
    end
    if kept(d.spec.name) or dropping[d.spec.name] then
      return
    end
    local p = record(d.spec.name)
    if p then
      state.activity(p, nil)
      -- The commit changed or the plugin is gone, so what was read before is stale.
      p.rev, p.got = nil, nil
      if d.kind == 'delete' then
        p.path, p.deleted = nil, true
      else
        p.path, p.deleted = d.path, nil
        if p.data.build then
          if adding then
            log.debug('disk', '%s: its build waits for vim.pack.add to return', p.name)
            queue[#queue + 1] = p
          else
            require('pep.build').start(p)
          end
        end
      end
    end
    if events.has('Pack') then
      events.emit('Pack', payload(d, p))
    end
  end,
})

return M
