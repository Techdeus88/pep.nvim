-- Which plugin provides which top-level module, kept between sessions, so the first
-- require() of a plugin's module need not list every plugin's lua/ folder. modules.lua
-- reads it, and scans as before when it does not fit: losing this file costs a scan.
--
-- Its key holds the time each lua/ folder last changed, which moves when a module is added
-- or removed: by an install, an update, a build, or you in a `dir` plugin. One stat a
-- plugin, far less than listing them.

local async = require('pep.async')
local log = require('pep.log')

local uv = vim.uv

local M = {}

local cache_file = vim.fs.joinpath(vim.fn.stdpath('cache') --[[@as string]], 'pep', 'modules.mpack')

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
  local f = io.open(cache_file, 'rb')
  if not f then
    return nil
  end
  local raw = f:read('*a')
  f:close()
  local ok, saved = pcall(vim.mpack.decode, raw)
  if ok and type(saved) == 'table' and saved.key == key and type(saved.tops) == 'table' then
    return saved.tops
  end
  return nil
end

---@type { key: string, tops: table<string, string[]> }? the newest map not written yet
local pending
---@type vim.async.Task?
local writer

--- Save a map, once startup is over: it costs startup nothing, and of the maps made on
--- the way there, with only some plugins registered, only the last is written.
---@param key string
---@param tops table<string, string[]>
function M.save(key, tops)
  pending = { key = key, tops = tops }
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
      while pending do
        local raw = vim.mpack.encode(pending)
        pending = nil
        local ok = async.write(cache_file, raw)
        log.debug('cache', 'module map %s: %s', ok and 'saved' or 'not saved', cache_file)
      end
    end
  )
end

return M
