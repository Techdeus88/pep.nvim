-- pep's own clones, for what the session's first vim.pack call would install: each in a
-- task of its own, so the editor runs meanwhile and :Pep cancel stops any of them.
--
-- vim.pack reads its lockfile once, at its first call, and from then on takes a plugin
-- as installed when the lockfile lists it: a folder pep cloned later would be cloned
-- over, fail, and be deleted. So pep clones only before that first call. It clones and
-- checks out as vim.pack would, fires vim.pack's install events, and disk.lua writes the
-- lockfile entries; vim.pack then finds them installed. After that first call, installs
-- go through vim.pack.

local async = require('pep.async')
local events = require('pep.events')
local git = require('pep.git')
local progress = require('pep.progress')
local state = require('pep.state')
local log = require('pep.log')

local api, uv = vim.api, vim.uv

local M = {}

-- As many at once as vim.pack runs.
M.parallel = 2 * (uv.available_parallelism() or 1)

---@class pep.Clone
---@field spec { src: string, name: string, version?: string|vim.VersionRange, data?: any } as vim.pack has it
---@field path string
---@field rev? string the lockfile's commit, checked out instead of what `version` names

---@class pep.CloneResult
---@field installed table<string, string> the commit checked out, by name
---@field failed table<string, string> why, by name: what git said, or 'cancelled'

---@class pep.Lead
---@field names table<string, true>
---@field ready async fun() called once all of them are on disk, while the rest still clone

---@type table<string, vim.async.Task> clones running, by name
local running = {}
---@type table<string, true> those :Pep cancel stopped
local stopped = {}

---@type vim.Version?
local git_version

---@async
---@return vim.Version
local function version_of_git()
  if not git_version then
    -- Any folder will do: git version reads no repo.
    local r = git.run({ 'version' }, uv.cwd() or '.')
    git_version = vim.version.parse(r.stdout or '') or vim.version.parse('0.0.0')
  end
  return git_version --[[@as vim.Version]]
end

--- Run git; raise with what it said when it fails.
---@async
---@param args string[]
---@param cwd string
---@param p? table the plugin whose row shows how far it is
---@param scale? pep.progress.Scale
---@return string stdout
local function run(args, cwd, p, scale)
  local handler, said
  if p and scale then
    handler, said = progress.reader(p, scale)
  end
  local r = git.run(args, cwd, { stderr = handler, group = true })
  if r.code ~= 0 then
    local msg = vim.trim(said and said() or r.stderr or '')
    error(msg ~= '' and msg or ('git %s exited with %d'):format(args[1], r.code), 0)
  end
  return vim.trim(r.stdout or '')
end

--- The commit to check out, as vim.pack picks it, with its errors.
---@async
---@param c pep.Clone
---@return string
local function target(c)
  if c.rev then
    return c.rev
  end
  local version = c.spec.version
  local look = git.look(c.path, version)
  if look.rev_to then
    return look.rev_to
  end
  local function list(name, l)
    return ('\n%s: %s'):format(name, table.concat(l, ', '))
  end
  if version == nil then
    error('the remote has no default branch', 0)
  elseif type(version) == 'string' then
    error(
      ('`%s` is not a branch/tag/commit. Available:'):format(version)
        .. list('Tags', look.refs.tags)
        .. list('Branches', look.refs.branches),
      0
    )
  end
  local semver = vim.tbl_filter(function(tag)
    return vim.version.parse(tag, { strict = true }) ~= nil
  end, look.refs.tags)
  error(
    'No versions fit constraint. Relax it or switch to branch. Available:'
      .. list('Versions', semver)
      .. list('Branches', look.refs.branches),
    0
  )
end

--- Clone, check out and make help tags, as vim.pack installs.
---@async
---@param c pep.Clone
---@return string sha checked out
local function clone_one(c)
  local p = state.plugins[c.spec.name]
  -- A row only for a plugin pep knows that is not local; the meter needs some table.
  p = p and not p.dir and p or {}
  local gv = version_of_git()
  local args = { 'clone', '--progress', '--no-checkout' }
  if vim.startswith(c.spec.src, 'file://') then
    args[#args + 1] = '--no-hardlinks'
  elseif gv >= vim.version.parse('2.27.0') then
    args[#args + 1] = '--filter=blob:none'
  end
  vim.list_extend(args, { '--origin', 'origin', c.spec.src, c.path })
  log.debug('clone', '%s: clone %s (git %s)', c.spec.name, c.spec.src, tostring(gv))
  run(args, uv.cwd() or vim.fs.dirname(c.path), p, 'clone')

  local sha = target(c)
  log.debug('clone', '%s: check out %s%s', c.spec.name, sha, c.rev and " (the lockfile's)" or '')
  progress.set(p, 45)
  run({ 'checkout', '--quiet', '--progress', sha }, c.path, p, 'files')
  local sub = { 'submodule', 'update', '--init', '--recursive' }
  if gv >= vim.version.parse('2.36.0') then
    sub[#sub + 1] = '--filter=blob:none'
  end
  log.debug('clone', '%s: submodules', c.spec.name)
  run(sub, c.path)

  async.main()
  -- Help tags made afresh; :helptags errors when doc/ has no help files.
  local doc = vim.fs.joinpath(c.path, 'doc')
  vim.fn.delete(vim.fs.joinpath(doc, 'tags'))
  if vim.fn.isdirectory(doc) == 1 then
    log.debug('clone', '%s: help tags', c.spec.name)
    pcall(vim.cmd.helptags, { doc, magic = { file = false } })
  end
  progress.set(p, 100)
  log.debug('clone', '%s: installed at %s', c.spec.name, sha)
  return sha
end

--- Remove what a clone left. A killed git may still be exiting: look again after it.
---@async
---@param path string
local function remove(path)
  log.debug('clone', 'remove %s', path)
  for _ = 1, 5 do
    vim.fs.rm(path, { recursive = true, force = true })
    async.sleep(20)
    if not uv.fs_stat(path) then
      return
    end
  end
end

---@param event 'PackChangedPre'|'PackChanged'
---@param list pep.Clone[]
local function fire(event, list)
  log.debug('clone', '%s for %d', event, #list)
  for _, c in ipairs(list) do
    local data = { active = false, kind = 'install', spec = vim.deepcopy(c.spec), path = c.path }
    api.nvim_exec_autocmds(event, { pattern = c.path, data = data })
  end
end

-- Whether this vim.pack sources a plugin's pkg.json scripts; read once.
local manifests ---@type boolean?

--- Source the plugin's pkg.json `install` script, as vim.pack does after PackChanged.
---@param c pep.Clone
local function install_script(c)
  if manifests == nil then
    local file = api.nvim_get_runtime_file('lua/vim/pack.lua', false)[1]
    local f = file and io.open(file)
    manifests = f ~= nil and (f:read('*a') or ''):find('pkg.json', 1, true) ~= nil
    if f then
      f:close()
    end
  end
  local f = manifests and io.open(vim.fs.joinpath(c.path, 'pkg.json'))
  if not f then
    return
  end
  local ok, m = pcall(vim.json.decode, f:read('*a') or '')
  f:close()
  local script = ok and type(m) == 'table' and type(m.scripts) == 'table' and m.scripts.install
  if type(script) ~= 'string' then
    return
  end
  local path = vim.fs.joinpath(c.path, script)
  log.debug('clone', '%s: source its pkg.json install script %s', c.spec.name, path)
  local sourced, err = pcall(vim._with, { cwd = c.path, o = { runtimepath = vim.o.runtimepath } }, function()
    vim.cmd.packadd({ c.spec.name, bang = true })
    vim.cmd.source({ path, magic = { file = false, bar = false } })
  end)
  if not sourced then
    events.report(('`%s` install script: %s'):format(c.spec.name, err), vim.log.levels.WARN, c.spec.name)
  end
end

---@param title string
---@param done integer
---@param total integer
---@param name? string
---@param status 'running'|'done'
local function report_progress(title, done, total, name, status)
  if events.has('Progress') then
    events.emit('Progress', { title = title, name = name, done = done, total = total, status = status })
  end
end

--- Clone a batch, several at once. What fails or is cancelled leaves nothing on disk.
--- PackChangedPre comes for the whole batch first, and PackChanged for what installed
--- once all have ended, as vim.pack fires them.
--- With `each`, every plugin of yours is reported as it installs.
---@async
---@param list pep.Clone[]
---@param each? boolean
---@param lead? pep.Lead those to clone first, and what to do once they are in
---@return pep.CloneResult
function M.run(list, each, lead)
  local res = { installed = {}, failed = {} } ---@type pep.CloneResult
  if #list == 0 then
    return res
  end
  local title = 'Installing plugins'
  log.debug('clone', 'batch of %d, %d at a time', #list, M.parallel)
  async.main()
  fire('PackChangedPre', list)
  if lead then
    -- The slots go in this order.
    local front, back = {}, {}
    for _, c in ipairs(list) do
      table.insert(lead.names[c.spec.name] and front or back, c)
    end
    list = vim.list_extend(front, back)
  end
  local slots = async.semaphore(M.parallel)
  local total, done, counted = #list, 0, {}
  local function count(name)
    if not counted[name] then
      counted[name] = true
      done = done + 1
      report_progress(title, done, total, name, 'running')
    end
  end
  report_progress(title, 0, total, nil, 'running')
  local tasks = {}
  for _, c in ipairs(list) do
    local name = c.spec.name
    stopped[name] = nil
    -- Returns how it went rather than raising: vim.async hands an error nobody awaits
    -- yet to the task that started it, and the batch awaits one clone at a time.
    local t = async.spawn(
      'pep clone ' .. name,
      ---@async
      function()
        slots:acquire()
        local t0 = uv.hrtime()
        local ok, out = pcall(clone_one, c)
        local ms = (uv.hrtime() - t0) / 1e6
        slots:release()
        async.main()
        count(name)
        -- What only the lockfile lists, or pep keeps itself, is not in the total either.
        if each and ok and not stopped[name] and state.plugins[name] then
          events.report(('installed %s · in %.1fs'):format(name, ms / 1000), nil, name)
        end
        return { ok = ok, res = out }
      end
    )
    running[name] = t
    tasks[#tasks + 1] = { c = c, t = t }
  end
  local led = lead
    and async.spawn(
      'pep clone lead',
      ---@async
      function()
        for _, x in ipairs(tasks) do
          if lead.names[x.c.spec.name] then
            local ok, r = async.pawait(x.t)
            if not ok or not r.ok or stopped[x.c.spec.name] then
              return
            end
          end
        end
        async.main()
        local ok, err = pcall(lead.ready)
        if not ok and err ~= 'closed' then
          events.report(tostring(err), vim.log.levels.ERROR)
        end
      end
    )

  for i, x in ipairs(tasks) do
    local name = x.c.spec.name
    local ok, r = async.pawait(x.t)
    if not ok and async.is_closing() then
      -- The batch itself is closing: so is every clone in it, with nothing left on disk.
      if led then
        led:close()
      end
      for j = i, #tasks do
        local y = tasks[j]
        running[y.c.spec.name] = nil
        y.t:close()
        vim.fs.rm(y.c.path, { recursive = true, force = true })
      end
      error(r, 0)
    end
    running[name] = nil
    if ok and r.ok and not stopped[name] then
      res.installed[name] = r.res
    else
      -- Not ok: closed, by :Pep cancel.
      res.failed[name] = (stopped[name] or not ok) and 'cancelled' or tostring(r.res)
      log.debug('clone', '%s: failed: %s', name, res.failed[name])
      count(name)
      remove(x.c.path)
    end
    stopped[name] = nil
  end
  if led then
    async.pawait(led)
  end

  async.main()
  local installed = vim.tbl_filter(function(c)
    return res.installed[c.spec.name] ~= nil
  end, list)
  fire('PackChanged', installed)
  for _, c in ipairs(installed) do
    install_script(c)
  end
  report_progress(title, total, total, nil, 'done')
  log.debug('clone', 'batch done: %d installed', #installed)
  return res
end

--- Stop clones: those named, or every one. Each leaves nothing on disk, and vim.pack
--- does not install it this session.
---@param names? string[]
---@return string[] stopped
function M.cancel(names)
  local res = {}
  for name, t in pairs(running) do
    if (not names or vim.list_contains(names, name)) and not t:completed() and not stopped[name] then
      log.debug('clone', '%s: cancel', name)
      stopped[name] = true
      t:close()
      res[#res + 1] = name
    end
  end
  table.sort(res)
  return res
end

--- The plugins pep is cloning now.
---@return string[]
function M.names()
  local res = {}
  for name, t in pairs(running) do
    if not t:completed() and not stopped[name] then
      res[#res + 1] = name
    end
  end
  table.sort(res)
  return res
end

return M
