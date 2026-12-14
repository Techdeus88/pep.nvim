-- Load a plugin when something requires one of its modules. The searcher sits last in
-- package.loaders, so a module that resolves normally never reaches it.
--
-- require() calls its searchers across a C call, so the searcher cannot yield: it is
-- one of the few places pep blocks, on the plugin's own load task, pumping the event
-- loop until it ends. A require() that would wait on itself (A's config requires B,
-- which needs A) is refused instead of deadlocking.

local events = require('pep.events')
local loader = require('pep.loader')
local disk = require('pep.disk')
local cache = require('pep.cache')
local state = require('pep.state')
local log = require('pep.log')

local uv = vim.uv

local M = {}

--- How many registrations are under way: setup()'s and add()'s tasks count it.
M.registering = 0

---@type table<string, pep.Plugin[]>? top-level module -> plugins, in declaration order; nil: scan on the next miss
local tops

---@type table<string, true> modules already warned about
local warned = {}

---@param p pep.Plugin
---@return string
local function dir_of(p)
  return p.path or disk.path_of(p)
end

---@param p pep.Plugin
---@return boolean
local function on_disk(p)
  return uv.fs_stat(dir_of(p)) ~= nil
end

--- A plugin with no files says nothing about its modules, so go by `main` and its name.
---@param p pep.Plugin
---@return string[]
local function guess_tops(p)
  local name = p.name:gsub('%.n?vim$', ''):gsub('%.lua$', ''):gsub('^n?vim%-', '')
  return { type(p.data.main) == 'string' and p.data.main:match('^[^.]+') or name }
end

---@param p pep.Plugin
---@return string[]
local function tops_of(p)
  if not on_disk(p) then
    return guess_tops(p)
  end
  local res, seen = {}, {}
  local lua = vim.fs.joinpath(dir_of(p), 'lua')
  for entry, kind in vim.fs.dir(lua) do
    if kind == 'link' then
      local stat = uv.fs_stat(vim.fs.joinpath(lua, entry))
      kind = stat and stat.type or kind
    end
    -- `neo-tree.lua` beside `neo-tree/` is one module, not two.
    local top = kind == 'file' and entry:match('^(.+)%.%w+$') or entry
    if top and not seen[top] then
      seen[top] = true
      res[#res + 1] = top
    end
  end
  return res
end

--- Which plugins have which top-level module: as the last session saved it, when no
--- plugin's lua/ folder has changed since, else read from those folders, and saved.
---@return table<string, pep.Plugin[]>
local function scan()
  -- Before the folders are read: one that changes meanwhile gives another key next time.
  local key = cache.key(state.list, dir_of)
  local names = cache.read(key)
  log.debug('require', 'module map: %s', names and 'from the cache' or 'read from the lua/ folders')
  if not names then
    names = {}
    for _, p in ipairs(state.list) do
      for _, top in ipairs(tops_of(p)) do
        names[top] = names[top] or {}
        table.insert(names[top], p.name)
      end
    end
    cache.save(key, names)
  end
  local res = {}
  for top, list in pairs(names) do
    res[top] = vim.tbl_map(function(name)
      return state.plugins[name]
    end, list)
  end
  return res
end

---@param p pep.Plugin
---@param mod string
---@return boolean
local function provides(p, mod)
  if not on_disk(p) then
    return true
  end
  local file = vim.fs.joinpath(dir_of(p), 'lua', (mod:gsub('%.', '/')))
  for _, suffix in ipairs({ '.lua', '/init.lua', '.so', '.dll' }) do
    if uv.fs_stat(file .. suffix) then
      return true
    end
  end
  return false
end

--- The plugins that could provide `mod`: none has loaded, or Lua would have found it.
---@param mod string
---@return pep.Plugin[]
local function providers(mod)
  tops = tops or scan()
  return vim.tbl_filter(function(p)
    return p.state ~= 'loaded' and p.data.module ~= false and provides(p, mod)
  end, tops[mod:match('^[^.]+')] or {})
end

--- A dependency still in `registered` would fail `p` for the rest of the session.
---@param p pep.Plugin
---@param seen? table<pep.Plugin, true>
---@return pep.Plugin?
local function unstarted_dep(p, seen)
  seen = seen or {}
  seen[p] = true
  for _, name in ipairs(p.deps) do
    local d = state.plugins[name]
    if d and not seen[d] then
      local found = d.state == 'registered' and d or unstarted_dep(d, seen)
      if found then
        return found
      end
    end
  end
end

--- Why `p` cannot load right now, or nil when it can.
---@param p pep.Plugin
---@return string?
local function refusal(p)
  if p.state == 'disabled' then
    return 'is disabled'
  elseif p.state == 'failed' then
    return p.failed_in == 'load' and ('failed to load: %s'):format(p.err) or 'is not installed'
  elseif not on_disk(p) then
    return 'is not installed'
  elseif p.state == 'registered' then
    return 'has not started yet'
  end
  local b = loader.building(p)
  if b then
    return b == p and 'is still building' or ('needs `%s`, which is still building'):format(b.name)
  end
  local dep = unstarted_dep(p, nil)
  if dep then
    return ('needs `%s`, which has not started yet'):format(dep.name)
  end
  if vim.in_fast_event() then
    return 'cannot load in a fast event'
  end
end

---@param p pep.Plugin
---@param mod string
---@param why string
---@return string
local function not_loaded(p, mod, why)
  return ("\n\tpep: `%s` provides '%s' but %s"):format(p.name, mod, why)
end

--- The first pending provider in declaration order, warning when others could also serve.
---@param found pep.Plugin[]
---@param mod string
---@return pep.Plugin
local function pick(found, mod)
  local pending = vim.tbl_filter(function(p)
    return p.state == 'pending'
  end, found)
  if #pending > 1 and not warned[mod] then
    warned[mod] = true
    local names = vim.tbl_map(function(p)
      return '`' .. p.name .. '`'
    end, pending)
    events.report(
      ("'%s' is in %s; loading the first declared"):format(mod, table.concat(names, ' and ')),
      vim.log.levels.WARN
    )
  end
  return pending[1] or found[1]
end

---@param mod string
---@return function|string|nil
local function search(mod)
  local found = providers(mod)
  if #found == 0 then
    log.debug('require', '%s: no plugin provides it%s', mod, M.registering > 0 and ' (yet: still registering)' or '')
    if M.registering > 0 then
      -- The plugin may be in a spec file setup() has not read yet.
      return '\n\tpep: setup() is still registering your plugins; '
        .. 'require this from a config, or after pep.load() of its plugin'
    end
    return nil
  end
  local p = pick(found, mod)
  local why = refusal(p)
  log.debug('require', '%s: from %s (%s)%s', mod, p.name, p.state, why and (', refused: ' .. why) or '')
  if why then
    return not_loaded(p, mod, why)
  end
  -- require() cannot yield, and pep does not block: a load that finishes at once (most do)
  -- is used; one that has to wait, for a build or a config that awaits, keeps going and
  -- this require() reports it.
  local loaded, cancelled = loader.load_at_once(p, 'require ' .. mod)
  if not loaded then
    return not_loaded(
      p,
      mod,
      loaded == nil and 'it is still loading; require it from its config, or after pep.load()'
        or cancelled == require('pep.async').CYCLE and 'it is still loading, and waits for this very require()'
        or cancelled and ('its load was cancelled: %s'):format(cancelled)
        or refusal(p)
        or 'did not load'
    )
  end
  -- Captured now: require() puts a sentinel in package.loaded before it calls the loader.
  local value = package.loaded[mod]
  if value ~= nil then
    return function()
      return value
    end
  end
  for _, searcher in ipairs(package.loaders) do
    if searcher ~= search then
      local fn = searcher(mod)
      if type(fn) == 'function' then
        return fn
      end
    end
  end
  return not_loaded(p, mod, 'it loaded without that module')
end

--- Read the plugins' lua/ folders again on the next miss: one was added, installed or built.
function M.forget()
  tops = nil
end

local subscribed = false

--- Add or remove the searcher.
---@param on boolean
function M.set(on)
  local at
  for i, searcher in ipairs(package.loaders) do
    if searcher == search then
      at = i
    end
  end
  if on and not at then
    log.debug('require', "searcher on: require() of a plugin's module loads it")
    table.insert(package.loaders, search)
  elseif at and not on then
    log.debug('require', 'searcher off')
    table.remove(package.loaders, at)
  end
  if on and not subscribed then
    subscribed = true
    events.on('Register', M.forget)
    events.on('Pack', M.forget)
    events.on('Build', M.forget)
  end
end

return M
