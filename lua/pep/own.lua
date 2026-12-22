-- pep as one of your plugins. setup() puts its spec ahead of yours, so it has a record like
-- any other: a row, a place in the counts and in pep.stats(), checks and updates. It is
-- loaded already, since your init.lua ran it, so it is never armed or loaded again: its
-- load time is how long setup() took to read and register your specs. `enabled` and
-- `cond` do not apply to it.
--
-- A spec of yours for pep.nvim merges into it, as two specs of one plugin do: pin it with
--   { 'Techdeus88/pep.nvim', version = vim.version.range('1.*') }
--
-- Where pep runs from vim.pack's folder, as the bootstrap clones it, vim.pack keeps it: in
-- the lockfile, updated with the rest. Run from a checkout of yours anywhere else, it is a
-- `dir` plugin: shown and counted, never touched.

local async = require('pep.async')
local disk = require('pep.disk')
local log = require('pep.log')

local M = {}

--- Where pep comes from when its checkout cannot say.
M.default_src = 'https://github.com/Techdeus88/pep.nvim'

--- Whether setup() adds pep's own spec. Off only in pep's tests, which count your plugins.
M.enabled = true

---@type string? the name of pep's record, once setup() registered it
M.name = nil

---@type integer? hrtime when setup() was called
local setup_start

---@async
---@param path string
---@return string
local function real(path)
  -- Normalized: on Windows fs_realpath gives backslashes, vim.fs.dirname forward slashes.
  return vim.fs.normalize(async.realpath(path) or path)
end

--- The url of a repo's origin remote, read from its .git/config: no git process at startup.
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

--- The commit checked out in `dir`, read from its .git files.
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

--- setup() starts: what pep's load time counts from.
function M.start()
  setup_start = vim.uv.hrtime()
end

--- pep's own spec entry, to go ahead of yours; nil when setup() adds none.
---@async
---@param own_dir string the folder pep runs from
---@return pep.Entry?
function M.entry(own_dir)
  if not M.enabled then
    return nil
  end
  local name = vim.fs.basename(own_dir)
  local origin = { file = 'pep.nvim (itself)' }
  local s ---@type table
  if vim.fs.dirname(real(own_dir)) == real(disk.dir) then
    s = { src = origin_of(own_dir) or M.default_src, name = name }
  else
    -- A checkout of yours: vim.pack must never update or delete it.
    s = { dir = own_dir, name = name }
  end
  s.load = 'now'
  M.name = name
  log.debug('own', 'pep as %s: %s', name, s.src or ('dir ' .. s.dir))
  return { spec = s, origin = origin }
end

--- pep's record, once registered.
---@return pep.Plugin?
function M.plugin()
  return M.name and require('pep.state').plugins[M.name] or nil
end

--- Whether `p` is pep's own record.
---@param p? pep.Plugin|string a record or a name
---@return boolean
function M.is(p)
  local name = type(p) == 'table' and p.name or p
  return M.name ~= nil and name == M.name
end

--- Mark pep loaded: it is, it runs this. Never armed, never loaded again.
function M.mark_loaded()
  local state = require('pep.state')
  local p = M.plugin()
  if not p or p.state ~= 'registered' then
    return
  end
  state.set(p, 'pending')
  state.set(p, 'loading')
  -- First in the load order: nothing loads before it. A `now` plugin whatever a spec of
  -- yours says, so stats() counts it once among now, later and trigger.
  p.order, p.load, p.when = 0, 'now', 'now'
  -- From setup() until your specs are registered: pep's own work, before any plugin of
  -- yours loads or installs, so stats() counts no load twice.
  if setup_start then
    p.load_ms = (vim.uv.hrtime() - setup_start) / 1e6
    log.debug('own', 'pep: setup() registered your specs in %.1fms', p.load_ms)
  end
  state.set(p, 'loaded', 'start')
end

--- Seed the lockfile with pep's entry when it has none, as vim.pack would write it.
--- Otherwise vim.pack finds a folder it never installed, cloned by your bootstrap, and says
--- it repaired the lock data.
---@async
function M.seed()
  local p = M.plugin()
  if not p or p.dir then
    return
  end
  local path = disk.path_of(p)
  if not vim.uv.fs_stat(path) then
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
  if lock.plugins[p.name] ~= nil then
    return
  end
  local rev = head_file(path)
  if rev then
    log.debug('own', 'seed: %s at %s into the lockfile', p.name, rev)
    lock.plugins[p.name] = { src = p.src, rev = rev }
    async.write(file, vim.json.encode(lock, { indent = '  ', sort_keys = true }) .. '\n')
  end
end

return M
