-- What pep keeps between sessions to start faster. Losing any of it costs only the time it
-- saves: what does not fit, or cannot be read, is worked out as if there were no cache.
--
-- * Which plugin provides which top-level module (modules.lua), so the first require() of
--   a plugin's module need not list every plugin's lua/ folder. Its key holds the time
--   each lua/ folder last changed, which moves when a module is added or removed: by an
--   install, an update, a build, or you in a `dir` plugin. One stat a plugin, far less
--   than listing them.
-- * Your spec files, compiled (spec.lua). Each is still read and still runs at every
--   start; only compiling it is saved, and only while its text is the very same.

local async = require('pep.async')
local log = require('pep.log')

local uv = vim.uv

local M = {}

local folder = vim.fs.joinpath(vim.fn.stdpath('cache') --[[@as string]], 'pep')

--- What is saved in one of the cache's files.
---@param name string
---@return table? saved nil: there is none, or it cannot be read
local function load_file(name)
  local f = io.open(vim.fs.joinpath(folder, name), 'rb')
  if not f then
    return nil
  end
  local raw = f:read('*a')
  f:close()
  local ok, saved = pcall(vim.mpack.decode, raw)
  return ok and type(saved) == 'table' and saved or nil
end

---@type table<string, table> what is not written yet, by file name
local pending = {}
---@type vim.async.Task?
local writer

--- Write `value` to one of the cache's files once startup is over, so it costs startup
--- nothing; of several until then, only the last is written.
---@param name string
---@param value table
local function save_file(name, value)
  pending[name] = value
  if writer and not writer:completed() then
    return
  end
  writer = async.spawn(
    'pep cache',
    ---@async
    function()
      async.main()
      async.entered(false)
      async.tick()
      while next(pending) do
        local file, what = next(pending)
        pending[file] = nil
        -- Beside it, then renamed over it: another Neovim never reads half a file, nor
        -- do two that write at once mix theirs. LuaJIT does not check bytecode it loads.
        local path = vim.fs.joinpath(folder, file)
        local tmp = ('%s.%d'):format(path, uv.os_getpid())
        local ok = async.write(tmp, vim.mpack.encode(what)) and uv.fs_rename(tmp, path)
        if not ok then
          uv.fs_unlink(tmp)
        end
        log.debug('cache', '%s: %s', path, ok and 'saved' or 'not saved')
      end
    end
  )
end

-- Modules ---------------------------------------------------------------------------

--- What the map depends on, as one string: the plugins in order, and their lua/ folders.
--- Plain text, not a hash: require() may run in a fast event, where vim.fn may not.
---@param plugins pep.Plugin[]
---@param dir_of fun(p: pep.Plugin): string
---@return string
function M.key(plugins, dir_of)
  local parts = {}
  for _, p in ipairs(plugins) do
    local dir = dir_of(p)
    local st = uv.fs_stat(vim.fs.joinpath(dir, 'lua'))
    local at
    if st then
      at = ('%d.%d'):format(st.mtime.sec, st.mtime.nsec)
    elseif uv.fs_stat(dir) then
      at = 'no lua'
    else
      -- Not on disk: modules.lua goes by its `main` and its name.
      at = 'missing ' .. tostring(p.data.main)
    end
    parts[#parts + 1] = ('%s\t%s\t%s'):format(p.name, dir, at)
  end
  return table.concat(parts, '\n')
end

--- The map saved under `key`: top-level module -> names of the plugins that have it.
---@param key string
---@return table<string, string[]>? tops nil: none saved, or it is for something else
function M.read(key)
  local saved = load_file('modules.mpack')
  return saved and saved.key == key and type(saved.tops) == 'table' and saved.tops or nil
end

--- Save a map. Of those made during startup, with only some plugins registered, only the
--- last is written.
---@param key string
---@param tops table<string, string[]>
function M.save(key, tops)
  save_file('modules.mpack', { key = key, tops = tops })
end

-- Spec files ------------------------------------------------------------------------

-- Bytecode is for the LuaJIT that made it.
local vm = jit and ('%s %s %s'):format(jit.version, jit.os, jit.arch) or _VERSION

---@type table<string, { text: string, code: string }>? compiled spec files, by path; nil: not read yet
local compiled

--- Compile a spec file, or take it compiled from an earlier session.
---@param file string
---@param text string what is in it now
---@return function? chunk, string? err
function M.compile(file, text)
  if not compiled then
    local saved = load_file('specs.mpack')
    compiled = saved and saved.vm == vm and type(saved.files) == 'table' and saved.files or {}
  end
  local c = compiled[file]
  if type(c) == 'table' and c.text == text and type(c.code) == 'string' then
    -- Nil when LuaJIT does not take it: compiled again below.
    local chunk = load(c.code, '@' .. file, 'b')
    if chunk then
      return chunk
    end
  end
  log.debug('cache', 'compile %s', file)
  local chunk, err = load(text, '@' .. file, 't')
  if chunk then
    -- With its debug info: errors and `pep.now` functions name their line as before.
    compiled[file] = { text = text, code = string.dump(chunk) }
    for path in pairs(compiled) do
      if not uv.fs_stat(path) then
        compiled[path] = nil
      end
    end
    save_file('specs.mpack', { vm = vm, files = compiled })
  end
  return chunk, err
end

return M
