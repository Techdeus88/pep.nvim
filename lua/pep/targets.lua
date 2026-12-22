-- What the public API takes to name plugins, made into names. Each function that acts on
-- plugins takes the same: nothing (every plugin), a name, an `owner/repo` or a URL, a spec
-- table as you would write it in your specs, a plugin record from pep.plugin(), or a list
-- of any of these.
--
--   'gamma'                               by name
--   'echasnovski/mini.nvim'               by src: its name is what vim.pack makes of it
--   { 'owner/repo', event = 'BufRead' }   a spec
--   { name = 'gamma' }                    a spec that only names it
--   pep.plugin('gamma')                   a record
--   { 'gamma', { 'owner/repo' }, ... }    a list of them

local state = require('pep.state')

local M = {}

---@alias pep.Target string|pep.Spec|pep.Plugin
---@alias pep.Targets pep.Target|pep.Target[]

---@param v table
---@return boolean
local function is_record(v)
  return type(v.name) == 'string' and type(v.data) == 'table' and v.state ~= nil
end

--- Whether a table names one plugin rather than being a list of them. `{ 'x' }` is either,
--- and both mean the same plugin.
---@param v table
---@return boolean
local function is_single(v)
  return is_record(v)
    or v.src ~= nil
    or v.dir ~= nil
    or type(v.name) == 'string'
    or (type(v[1]) == 'string' and v[2] == nil)
end

--- One target's name: a record's or a spec's own, a registered name as it is, or else what
--- vim.pack derives from the src.
---@param v pep.Target
---@return string? name
local function name_of(v)
  if type(v) == 'string' then
    if v == '' then
      return nil
    end
    if state.plugins[v] then
      return v
    end
    local s = require('pep.spec').normalize(v)
    return s and require('pep.spec').name(s) or v
  end
  if type(v) ~= 'table' then
    return nil
  end
  if is_record(v) or (type(v.name) == 'string' and v.name ~= '') then
    return v.name
  end
  local s = require('pep.spec').normalize(v)
  local name = s and require('pep.spec').name(s)
  return name ~= '' and name or nil
end

---@param v any
---@param out string[]
---@param seen table<string, true>
---@param bad any[]
local function collect(v, out, seen, bad)
  if type(v) == 'table' and not is_single(v) then
    for _, item in ipairs(v) do
      collect(item, out, seen, bad)
    end
    return
  end
  local name = name_of(v)
  if not name then
    bad[#bad + 1] = v
  elseif not seen[name] then
    seen[name] = true
    out[#out + 1] = name
  end
end

--- The names these targets come to, in the order given, each once.
---@param targets? pep.Targets nil: every plugin, which is nil again
---@return string[]? names nil when no target was given
---@return any[] bad what names no plugin: not a string or a spec
function M.names(targets)
  if targets == nil then
    return nil, {}
  end
  local out, bad = {}, {}
  collect(targets, out, {}, bad)
  return out, bad
end

--- The spec tables among the targets that no registered plugin has yet: what install()
--- registers before it installs.
---@param targets? pep.Targets
---@return pep.Spec[]
function M.new_specs(targets)
  local res = {}
  local function walk(v)
    if type(v) == 'string' then
      -- A src, `owner/repo` or a URL, is a spec too; a bare name is not.
      if v:find('/') and not state.plugins[name_of(v) or ''] then
        res[#res + 1] = v
      end
      return
    end
    if type(v) ~= 'table' then
      return
    end
    if not is_single(v) then
      for _, item in ipairs(v) do
        walk(item)
      end
      return
    end
    if is_record(v) then
      return
    end
    local name = name_of(v)
    -- Only a spec with a source can install: `{ name = 'x' }` alone names one, and so does
    -- `{ 'x' }`, as the string 'x' does. A src has a `/`, `owner/repo` or a URL; a local
    -- plugin has its `dir`.
    local s = require('pep.spec').normalize(v)
    local dir = v.dir or (type(v.data) == 'table' and v.data.dir)
    local sourced = s ~= nil and (type(dir) == 'string' or s.src:find('/') ~= nil)
    if name and sourced and not state.plugins[name] then
      res[#res + 1] = v
    end
  end
  walk(targets)
  return res
end

--- A line on what is not a target.
---@param bad any[]
---@return string
function M.describe(bad)
  return table.concat(
    vim.tbl_map(function(v)
      return (vim.inspect(v, { newline = ' ', indent = '' }):sub(1, 60))
    end, bad),
    ', '
  )
end

return M
