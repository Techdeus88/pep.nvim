-- pep and its extensions, which pep keeps on disk and current through vim.pack without
-- a word. They are none of your plugins and have no record: no row, count, load order or
-- stats. vim.pack gets them with your plugins, so its lockfile tracks them and a clean
-- leaves them alone. Each full update check fetches them in the background, and they then
-- move to what it fetched, offline. The new code runs after a restart.

local async = require('pep.async')
local disk = require('pep.disk')
local git = require('pep.git')
local spec = require('pep.spec')
local log = require('pep.log')

local M = {}

---@class pep.Kept
---@field src string its origin remote
---@field path string
---@field version? string|vim.VersionRange the pin, from `self` or a spec of yours
---@field self? true pep itself, not an extension
---@field loaded? string the commit checked out at startup: the code this session runs

---@type table<string, pep.Kept> by name
M.kept = {}

-- What pep itself follows when nothing pins it: releases, never a branch.
M.releases = vim.version.range('1.*')

---@param k pep.Kept
---@return string|vim.VersionRange?
local function pin(k)
  if k.version == nil and k.self then
    return M.releases
  end
  return k.version
end

---@type vim.async.Task? the update under way: one more asked for meanwhile gets this one's
local updating

---@async
---@param path string
---@return string
local function real(path)
  -- Normalized: on Windows fs_realpath gives backslashes, vim.fs.dirname forward slashes.
  return vim.fs.normalize(async.realpath(path) or path)
end

--- The url of a repo's origin remote, read from its .git/config.
---@async
---@param dir string
---@return string?
local function origin_of(dir)
  local text = async.read(vim.fs.joinpath(dir, '.git', 'config'))
  if not text then
    return
  end
  local section = text:match('%[remote "origin"%](.-)\n%[') or text:match('%[remote "origin"%](.*)$')
  return section and section:match('\n%s*url%s*=%s*(%S+)')
end

--- The commit checked out in `dir`, read from its .git files: no git process at startup.
---@async
---@param dir string
---@return string?
local function head_file(dir)
  ---@async
  local function read(name)
    return async.read(vim.fs.joinpath(dir, '.git', name)) or ''
  end
  local h = vim.trim(read('HEAD'))
  local ref = h:match('^ref:%s*(%S+)')
  if not ref then
    return h:match('^%x+$')
  end
  return vim.trim(read(ref)):match('^%x+$') or (read('packed-refs') .. '\n'):match('(%x+) ' .. vim.pesc(ref) .. '\n')
end

--- Keep the repo at `dir`, when it is in vim.pack's folder: a checkout anywhere else is yours.
---@async
---@param dir string
---@param opts? table `version`, `tag`, `branch` or `commit`, as a spec pins
---@param own? boolean pep itself
local function add(dir, opts, own)
  if vim.fs.dirname(real(dir)) ~= real(disk.dir) then
    log.debug('keep', '%s is not under %s: vim.pack does not keep it', dir, disk.dir)
    return
  end
  local src = origin_of(dir)
  if not src then
    log.debug('keep', '%s has no origin remote: not kept', dir)
    return
  end
  local name = vim.fs.basename(dir)
  local s = spec.normalize(vim.tbl_extend('force', opts or {}, { src = src }))
  M.kept[name] = {
    src = src,
    path = vim.fs.joinpath(disk.dir, name),
    version = s and s.version,
    self = own or nil,
    loaded = head_file(dir),
  }
end

--- Seed the lockfile with each one missing from it, as vim.pack would write it. Otherwise
--- vim.pack finds a folder it never installed, pep cloned by your bootstrap say, and
--- says it repaired the lock data.
---@async
function M.seed()
  if not next(M.kept) then
    return
  end
  local file = disk.lockfile()
  local text = async.read(file)
  local lock = {}
  if text then
    local ok, res = pcall(vim.json.decode, text)
    if not ok or type(res) ~= 'table' then
      return
    end
    lock = res
  end
  lock.plugins = type(lock.plugins) == 'table' and lock.plugins or {}
  local wrote = false
  for name, k in vim.spairs(M.kept) do
    if lock.plugins[name] == nil then
      local rev = k.loaded or vim.trim(git.run({ 'rev-parse', 'HEAD' }, k.path).stdout or '')
      if rev:find('^%x+$') then
        log.debug('keep', 'seed: %s at %s into the lockfile', name, rev)
        lock.plugins[name], wrote = { src = k.src, rev = rev }, true
      end
    end
  end
  if wrote then
    async.write(file, vim.json.encode(lock, { indent = '  ', sort_keys = true }) .. '\n')
  end
end

--- Find what to keep: pep, unless `self` is false, and each extension setup() loaded.
---@param own_dir string pep's folder
---@param self_opt boolean|table `self`: a table pins it
---@async
function M.collect(own_dir, self_opt)
  M.kept = {}
  if self_opt ~= false then
    add(own_dir, type(self_opt) == 'table' and self_opt or nil, true)
  end
  for name, k in pairs(M.kept) do
    log.debug('keep', 'keeps %s at %s (loaded %s)', name, k.path, k.loaded or '?')
  end
  if next(M.kept) == nil then
    log.debug('keep', 'keeps nothing (self = %s)', tostring(self_opt))
  end
end

--- Your specs, less any of pep or an extension: those are kept here, with the pin the
--- spec gives when `self` gives none.
---@param entries pep.Entry[]
---@return pep.Entry[]
function M.drop(entries)
  if not next(M.kept) then
    return entries
  end
  return vim.tbl_filter(function(e)
    local s = spec.normalize(e.spec)
    local k = s and M.kept[spec.name(s)]
    if not k then
      return true
    end
    if k.version == nil and s then
      k.version = s.version
    end
    return false
  end, entries)
end

--- The vim.pack specs, to add beside your plugins.
---@return vim.pack.Spec[]
function M.specs()
  local out = {}
  for name, k in vim.spairs(M.kept) do
    out[#out + 1] = { src = k.src, name = name, version = pin(k) }
  end
  return out
end

---@async
---@param name string
---@param errs table<string, string>
---@return string? rev_to the commit it moves to, when it is behind
local function fetch(name, errs)
  local k = M.kept[name]
  local r = async.with_repos(
    { name },
    ---@async
    function()
      return git.fetch(k.path)
    end
  )
  if r.code ~= 0 then
    local err = vim.trim(r.stderr or '')
    errs[name] = err ~= '' and err or ('exit ' .. r.code)
    log.debug('keep', 'fetch %s failed: %s', name, errs[name])
    return
  end
  local look = git.look(k.path, pin(k))
  local behind = look.rev ~= look.rev_to and look.rev_to or nil
  log.debug('keep', '%s: at %s, newest %s', name, look.rev or '?', look.rev_to or '?')
  -- The newest release can be older than what is checked out, as on a fresh clone of
  -- the default branch: never move back on your behalf.
  if behind and k.self and k.version == nil and git.is_ancestor(behind, k.path) then
    return
  end
  return behind
end

---@async
---@return table<string, string> moved, table<string, string> errs
local function update()
  local errs = {}
  ---@type table<string, string> the commit each one behind moves to
  local behind = {}
  local names = vim.tbl_keys(M.kept)
  table.sort(names)
  local tasks = {}
  for _, name in ipairs(names) do
    tasks[#tasks + 1] = async.child(
      'pep fetch ' .. name,
      ---@async
      function()
        behind[name] = fetch(name, errs)
      end
    )
  end
  local next_task = async.iter(tasks)
  while next_task() do
  end
  local these = vim.tbl_keys(behind)
  table.sort(these)
  -- vim.pack holds Neovim while it works, so only when there is something new.
  log.debug('keep', 'update: behind %s', these)
  if #these == 0 then
    return {}, errs
  end
  local ok, err = disk.quiet(vim.pack.update, these, { force = true, offline = true })
  if not ok then
    errs['vim.pack'] = tostring(err)
  end
  local moved = {}
  for _, name in ipairs(these) do
    local look = git.look(M.kept[name].path, pin(M.kept[name]))
    moved[name] = look.rev == behind[name] and look.rev or nil
  end
  return moved, errs
end

--- Fetch each in the background, then move it to what it fetched, offline and in
--- silence. The task ends with the ones that moved, each with its new commit, and the
--- ones that failed, each with git's or vim.pack's message. One asked for while an
--- update is under way is that update.
---@return vim.async.Task
function M.update()
  if not (updating and not updating:completed()) then
    updating = async.spawn('pep keep update', update)
  end
  return updating
end

--- `:pep update pep`: update pep and its extensions now, as each full check does in
--- the background, and say on the footer how it went. With `confirm`, the footer asks
--- first. The new code runs after a restart.
---@param confirm? boolean
function M.update_now(confirm)
  local events = require('pep.events')
  return async.spawn(
    'pep update pep',
    ---@async
    function()
      local ask = { verb = 'Update', names = { 'pep' }, footer = true, question = 'Update pep?' }
      if confirm and not require('pep').ask_async(ask) then
        return
      end
      local ui = package.loaded['pep.features.ui']
      if ui then
        ui.open()
      end
      local moved, errs = async.await(M.update())
      for _, err in vim.spairs(errs) do
        events.report(('could not update pep: %s'):format(err), vim.log.levels.ERROR)
      end
      -- Against the code running, not what this update moved: a check may have moved it first.
      local rev, newer
      for name, k in vim.spairs(M.kept) do
        local now = head_file(k.path)
        if now and (moved[name] or (k.loaded and now ~= k.loaded)) then
          newer = newer or now
        end
        rev = k.self and now or rev
      end
      if not newer then
        if next(errs) == nil then
          events.report('pep is up to date')
        end
        return
      end
      -- pep's own commit; with `self = false`, the extension that moved.
      events.report(('pep updated to %s · restart to use it'):format((rev or newer):sub(1, 7)))
    end
  )
end

return M
