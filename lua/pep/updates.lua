-- Update checks, part of the core as installs and loads are: `:Pep check` fetches each
-- plugin and says which have updates, moving none; so does :Pep sync once it is done.
--   pep.check(names?, opts?)  the same, as a task
--   pep.updates()             what the last check found
--
-- What opens a list of your plugins calls pep.check(nil, { due = true }). That fetches every
-- plugin when the last full check, in any Neovim, is an hour old; before that it only
-- compares each repo with what was last fetched, without the network. When the last full
-- check began is kept in the state folder, as pep/state.json:
--   {"checker":{"last_check":1797283371}}
-- What has just been cloned is as new as a check would find it, so a first start counts as
-- one, and nothing is checked on its behalf until that is an hour old.
--
-- Fetches run side by side, each holding its repo's lock, so an update of that repo waits
-- for it, and each shows how far it is on its plugin's row. A fetch the network failed is
-- tried again (git.fetch); closing the check's task stops every fetch still running, and a
-- check that ended that way does not count as a full one.

local async = require('pep.async')
local events = require('pep.events')
local git = require('pep.git')
local ops = require('pep.ops')
local progress = require('pep.progress')
local state = require('pep.state')
local log = require('pep.log')

local M = {}

---@class pep.Update
---@field from string the checked-out commit
---@field to string where an update would move it
---@field commits integer how many commits that is ahead of `from`; 0 when it moves back

--- At most this many fetches at once, as vim.pack runs its own.
local parallel = 2 * (vim.uv.available_parallelism() or 1)

local title = 'Checking for updates'

--- How old the last full check may be, in seconds, before one is due.
local every = 3600

local state_file = vim.fs.joinpath(vim.fn.stdpath('state') --[[@as string]], 'pep', 'state.json')

---@type table<string, pep.Update>
local found = {}
local installing = false
local cloned ---@type integer? when a batch installed all there is: a first start
local due_task ---@type vim.async.Task?
local started = false

--- A task of its own, for a check nobody may await: an error in it is reported.
---@param name string
---@param fn async fun(...): ...
---@param ... any
---@return vim.async.Task
local function spawn(name, fn, ...)
  return async.loud(async.spawn('pep ' .. name, fn, ...), name)
end

--- What the state file holds; an empty table when there is none, or it is not JSON.
---@async
---@return table<string, any>
local function read_state()
  local ok, saved = pcall(vim.json.decode, async.read(state_file) or '')
  return ok and type(saved) == 'table' and saved or {}
end

--- When the last full check began, in seconds since 1970; 0: never.
---@param saved table<string, any>
---@return integer
local function last_check(saved)
  local checker = saved.checker
  return type(checker) == 'table' and tonumber(checker.last_check) or 0
end

--- Keep when the last full check began. The rest of the file stays as it is.
---@async
---@param at integer
---@param instead_of? integer only when the file still says this
---@return integer before what it said
local function keep_time(at, instead_of)
  local saved = read_state()
  local before = last_check(saved)
  if instead_of and before ~= instead_of then
    return before
  end
  saved.checker = type(saved.checker) == 'table' and saved.checker or {}
  saved.checker.last_check = at
  if not async.write(state_file, vim.json.encode(saved)) then
    log.debug('check', 'could not write %s', state_file)
  end
  return before
end

--- Whether a full check that began at `at` is too old. One from the future is: the clock
--- was set back.
---@param at integer
---@return boolean
local function old(at)
  local age = os.time() - at
  return age < 0 or age >= every
end

--- The plugins a check can fetch: on disk, and from git. A local `dir` is yours.
---@param names? string[]
---@return pep.Plugin[]
local function checkable(names)
  local list = names and vim.tbl_map(function(name)
    return state.plugins[name]
  end, names) or state.list
  return vim.tbl_filter(function(p)
    return p.path ~= nil and not p.dir
  end, list)
end

--- Where an update would move a plugin, from what was last fetched: no network.
---@async
---@param p pep.Plugin
---@return pep.Update? update nil: up to date
local function compare(p)
  local look = git.look(p.path, p.version)
  if not (look.rev and look.rev_to) or look.rev == look.rev_to then
    log.debug('check', '%s: up to date at %s', p.name, look.rev or '?')
    return nil
  end
  local count = git.run({ 'rev-list', '--count', look.rev .. '..' .. look.rev_to }, p.path)
  local n = tonumber(vim.trim(count.stdout or '')) or 0
  log.debug('check', '%s: %s -> %s, %d commits', p.name, look.rev, look.rev_to, n)
  return { from = look.rev, to = look.rev_to, commits = n }
end

--- Fetch one plugin and read where an update would move it.
---@async
---@param p pep.Plugin
---@return pep.Update? update nil: up to date
---@return string? err why its fetch failed
local function check_one(p)
  local metered = p.activity == nil
  if metered then
    state.activity(p, 'checking')
  end
  -- What a get told is from before this fetch.
  p.got = nil
  local read, said = progress.reader(p, 'fetch')
  local ok, r, update = pcall(
    async.with_repos,
    { p.name },
    ---@async
    function()
      local fetched = git.fetch(p.path, read)
      -- Before the lock goes: an update waiting for it moves the repo, and what was read
      -- before that would be kept after it, as an update still to come.
      return fetched, fetched.code == 0 and compare(p) or nil
    end
  )
  if metered and p.activity == 'checking' then
    state.activity(p, nil)
  end
  if not ok then
    error(r, 0)
  end
  ---@cast r vim.SystemCompleted
  if r.code ~= 0 then
    local err = vim.trim(said())
    log.debug('check', '%s: fetch failed: %s', p.name, err)
    return nil, err ~= '' and err or ('git exited with ' .. r.code)
  end
  return update
end

---@class pep.CheckResult
---@field names string[] what it checked
---@field updates table<string, pep.Update> what has an update
---@field failed table<string, string> what it could not fetch, with git's reason
---@field ms number

--- One line on what a check found.
---@param d pep.CheckResult
---@return string
local function summary(d)
  local names = vim.tbl_keys(d.updates)
  table.sort(names)
  local parts = {}
  if #names == 0 then
    parts[1] = ('%s up to date'):format(ops.count(#d.names - vim.tbl_count(d.failed), 'plugin'))
  else
    local each = vim.tbl_map(function(name)
      local n = d.updates[name].commits
      return n > 0 and ('%s (%s)'):format(name, ops.count(n, 'commit')) or ('%s (moves back)'):format(name)
    end, names)
    parts[1] = ('%s: %s'):format(ops.count(#names, 'update'), table.concat(each, ', '))
  end
  local failed = vim.tbl_keys(d.failed)
  if #failed > 0 then
    parts[#parts + 1] = ('%s could not be fetched: %s'):format(ops.count(#failed, 'plugin'), ops.list(failed))
  end
  parts[#parts + 1] = ('in %.1fs'):format(d.ms / 1000)
  return table.concat(parts, ' · ')
end

---@param plugins pep.Plugin[]
---@return pep.CheckResult
local function nothing_yet(plugins)
  local names = vim.tbl_map(function(p)
    return p.name
  end, plugins)
  return { names = names, updates = {}, failed = {}, ms = 0 }
end

--- Run `one` for each plugin, a few at a time, and keep what it finds.
---@async
---@param plugins pep.Plugin[]
---@param one async fun(p: pep.Plugin): pep.Update?, string?
---@param after? fun(p: pep.Plugin, done: integer)
---@return pep.CheckResult
local function each(plugins, one, after)
  local start = vim.uv.hrtime()
  local d = nothing_yet(plugins)
  local slots = async.semaphore(parallel)
  local done = 0
  local tasks = {}
  for _, p in ipairs(plugins) do
    tasks[#tasks + 1] = async.child(
      'pep check ' .. p.name,
      ---@async
      function()
        slots:acquire()
        local ok, update, err = pcall(one, p)
        slots:release()
        if not ok then
          error(update, 0)
        end
        d.updates[p.name], d.failed[p.name] = update, err
        if not err then
          found[p.name] = update
        end
        done = done + 1
        if after then
          after(p, done)
        end
      end
    )
  end
  local next_task = async.iter(tasks)
  while next_task() do
  end
  d.ms = (vim.uv.hrtime() - start) / 1e6
  return d
end

--- The payload of Checked.
---@param d pep.CheckResult
---@param offline? boolean
---@return table
local function checked(d, offline)
  local updates = vim.tbl_keys(d.updates)
  table.sort(updates)
  log.debug('check', 'done in %.1fms: updates %s; failed %s', d.ms, updates, vim.tbl_keys(d.failed))
  return { names = d.names, failed = vim.tbl_keys(d.failed), ms = d.ms, updates = updates, offline = offline }
end

--- Compare every plugin, or `names`, with what was last fetched. It says nothing: only
--- Checked tells that it is done.
---@async
---@param names? string[]
---@return pep.CheckResult
local function check_offline(names)
  local plugins = checkable(names)
  log.debug('check', 'compare %s offline, %d at a time', plugins, parallel)
  local d = each(
    plugins,
    ---@async
    function(p)
      -- After a fetch or an update of it that is under way, not from before that.
      return async.with_repos(
        { p.name },
        ---@async
        function()
          return compare(p)
        end
      )
    end
  )
  events.emit('Checked', checked(d, true))
  return d
end

--- Check `names`, or every plugin, for updates. Framed by Checking and Checked, and
--- reported in one line; each failed fetch is reported with git's reason. One of every
--- plugin is a full check: the next is due an hour after it.
---@async
---@param names? string[]
---@param unasked? boolean when nothing could be fetched, say so once, not for each plugin
---@return pep.CheckResult
local function run(names, unasked)
  local plugins = checkable(names)
  local full = names == nil and #plugins > 0
  -- Before it starts, so another Neovim does not start one too.
  local now = os.time()
  local before = full and keep_time(now) or 0
  log.debug('check', 'check %s, %d at a time', plugins, parallel)
  events.emit('Checking', { names = nothing_yet(plugins).names })
  local reached = 0
  local ok, d = pcall(each, plugins, check_one, function(p, done)
    reached = done
    if events.has('Progress') then
      events.emit('Progress', { title = title, name = p.name, done = done, total = #plugins, status = 'running' })
    end
  end)
  if not ok then
    -- Closed, or it failed. Whoever shows a check under way must hear that it is over, and
    -- it was no full check: the next open tries again. In a task of its own, as this one
    -- may be closing and can wait for nothing more.
    if full then
      spawn('check time', keep_time, before, now)
    end
    if events.has('Progress') then
      events.emit('Progress', { title = title, done = reached, total = #plugins, status = 'done' })
    end
    events.emit('Checked', checked(nothing_yet({})))
    error(d, 0)
  end
  if events.has('Progress') then
    events.emit('Progress', { title = title, done = #plugins, total = #plugins, status = 'done' })
  end
  local none = #plugins > 0 and vim.tbl_count(d.failed) == #plugins
  if full and none then
    -- No network, most likely: that was no check, and the next open tries again.
    keep_time(before, now)
  end
  events.emit('Checked', checked(d))
  if none and unasked then
    local name = d.names[1]
    local why = vim.split(d.failed[name], '\n')[1]
    events.report(('could not check for updates: %s'):format(why), vim.log.levels.WARN)
    return d
  end
  for name, err in vim.spairs(d.failed) do
    events.report(('could not fetch `%s`: %s'):format(name, err), vim.log.levels.WARN, name)
  end
  events.report(summary(d))
  return d
end

---@async
---@return pep.CheckResult
local function check_due()
  if installing or (cloned and not old(cloned)) or #checkable() == 0 then
    return nothing_yet({})
  elseif old(last_check(read_state())) then
    return run(nil, true)
  end
  return check_offline()
end

---@class pep.CheckOpts
---@field offline? boolean compare with what was last fetched, without the network
---@field due? boolean fetch only when the last full check is an hour old, else as `offline`

--- What checks found, by plugin name: those with updates.
---@return table<string, pep.Update>
function M.updates()
  return found
end

--- Run a check inline inside an existing async task.
---@async
---@param names? string[]
---@return pep.CheckResult
function M.run(names)
  return run(names)
end

--- The names there is a plugin for, each once; it says which there is none for.
---@param names string[]
---@return string[]
local function known(names)
  local there, unknown, seen = {}, {}, {}
  for _, name in ipairs(names) do
    if not seen[name] then
      seen[name] = true
      table.insert(state.plugins[name] and there or unknown, name)
    end
  end
  if #unknown > 0 then
    events.report(('check(): no plugin %s'):format(table.concat(unknown, ', ')), vim.log.levels.WARN)
  end
  return there
end

--- Check these plugins, or all, for updates. With none of those named there, nothing is
--- checked, and the result is empty.
---@param names? string[]
---@param opts? pep.CheckOpts
---@return vim.async.Task<pep.CheckResult>
function M.check(names, opts)
  opts = opts or {}
  if opts.due then
    -- Opened again while it runs: that one will do.
    if not due_task or due_task:completed() then
      due_task = spawn('check', check_due)
    end
    return due_task
  end
  names = names and known(names)
  if names and #names == 0 then
    return async.spawn('pep check', function()
      return nothing_yet({})
    end)
  end
  return spawn('check', opts.offline and check_offline or run, names)
end

--- Listen to install, pack and sync events.
function M.start()
  if started then
    return
  end
  started = true
  events.on('Installing', function()
    installing = true
  end)
  events.on('Installed', function(d)
    installing = false
    local all = checkable()
    for _, p in ipairs(all) do
      if not vim.list_contains(d.names, p.name) then
        return
      end
    end
    if #all > 0 then
      cloned = os.time()
      log.debug('check', 'all %d plugins were just cloned: that counts as a full check', #all)
      spawn('check time', keep_time, cloned)
    end
  end)
  events.on('Pack', function(d)
    if d.kind == 'update' or d.kind == 'delete' then
      found[d.name] = nil
    end
  end)
  events.on('Synced', function()
    spawn('check', run)
  end)
end

return M
