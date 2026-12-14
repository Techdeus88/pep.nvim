-- The updates add-on: `:Pep check` fetches each plugin and says which have updates, moving
-- none; so does :Pep sync once it is done. It never checks unasked.
--   pep.check(names?)  the same, as a task
--   pep.updates()      what the last check found
--
-- Fetches run side by side, each holding its repo's lock, so an update of that repo waits
-- for it, and each shows how far it is on its plugin's row. A fetch the network failed is
-- tried again (git.fetch); closing the check's task stops every fetch still running.

local async = require('pep.async')
local events = require('pep.events')
local git = require('pep.git')
local ops = require('pep.ops')
local progress = require('pep.progress')
local state = require('pep.state')
local log = require('pep.log')

---@class pep.Update
---@field from string the checked-out commit
---@field to string where an update would move it
---@field commits integer how many commits that is ahead of `from`; 0 when it moves back

--- At most this many fetches at once, as vim.pack runs its own.
local parallel = 2 * (vim.uv.available_parallelism() or 1)

local title = 'Checking for updates'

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
  local ok, r = pcall(
    async.with_repos,
    { p.name },
    ---@async
    function()
      return git.fetch(p.path, read)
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

--- Check `names`, or every plugin, for updates. Framed by Checking and Checked, and
--- reported in one line; each failed fetch is reported with git's reason.
---@async
---@param found table<string, pep.Update> what checks have found so far, kept up to date
---@param names? string[]
---@return pep.CheckResult
local function check(found, names)
  local plugins = checkable(names)
  local start = vim.uv.hrtime()
  local d = {
    names = vim.tbl_map(function(p)
      return p.name
    end, plugins),
    updates = {},
    failed = {},
    ms = 0,
  }
  log.debug('check', 'check %s, %d at a time', plugins, parallel)
  events.emit('Checking', { names = d.names })
  local slots = async.semaphore(parallel)
  local done = 0
  local tasks = {}
  for _, p in ipairs(plugins) do
    tasks[#tasks + 1] = async.child(
      'pep check ' .. p.name,
      ---@async
      function()
        slots:acquire()
        local ok, update, err = pcall(check_one, p)
        slots:release()
        if not ok then
          error(update, 0)
        end
        d.updates[p.name], d.failed[p.name] = update, err
        if not err then
          found[p.name] = update
        end
        done = done + 1
        if events.has('Progress') then
          events.emit('Progress', { title = title, name = p.name, done = done, total = #plugins, status = 'running' })
        end
      end
    )
  end
  local next_task = async.iter(tasks)
  while next_task() do
  end
  d.ms = (vim.uv.hrtime() - start) / 1e6
  if events.has('Progress') then
    events.emit('Progress', { title = title, done = done, total = #plugins, status = 'done' })
  end
  local updates = vim.tbl_keys(d.updates)
  table.sort(updates)
  log.debug('check', 'done in %.1fms: updates %s; failed %s', d.ms, updates, vim.tbl_keys(d.failed))
  events.emit('Checked', { names = d.names, failed = vim.tbl_keys(d.failed), ms = d.ms, updates = updates })
  for name, err in vim.spairs(d.failed) do
    events.report(('could not fetch `%s`: %s'):format(name, err), vim.log.levels.WARN, name)
  end
  events.report(summary(d))
  return d
end

---@class pep.Api
---@field check? fun(names?: string[]): vim.async.Task<pep.CheckResult> check these plugins, or all, for updates
---@field updates? fun(): table<string, pep.Update> what checks found, by plugin name: those with updates. One the
---last check did not reach keeps what an earlier one said

---@async
---@param me pep.Me
return function(me)
  ---@type table<string, pep.Update>
  local found = {}

  me.offer('updates', function()
    return found
  end)
  me.offer('check', function(names)
    return me.task('check', check, found, names)
  end)
  me.command('check', {
    ---@async
    run = function(args)
      local names
      if #args > 0 then
        local known = require('pep.command').plugins(args)
        if #known == 0 then
          return
        end
        names = vim.tbl_map(function(p)
          return p.name
        end, known)
      end
      check(found, names)
    end,
    complete = function()
      return require('pep.command').plugin_names()
    end,
  })

  for name, d in me.events('Pack', 'Synced') do
    if name == 'Synced' then
      me.task('check', check, found)
    elseif d.kind == 'update' or d.kind == 'delete' then
      -- That settles what a check found about it.
      found[d.name] = nil
    end
  end
end
