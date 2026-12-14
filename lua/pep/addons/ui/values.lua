-- Options and specs as lines of text: a Lua value printed as you would write it, the options
-- you gave beside the defaults, and where a loaded plugin keeps its defaults.

local cells = require('pep.addons.ui.cells')

local M = {}

-- The most lines one value gets: a spec may hold a table of any size.
local most = 60

--- Where a function is, as `coding.lua:41`.
---@param fn function
---@return string
local function place(fn)
  local info = debug.getinfo(fn, 'S')
  if info.what == 'C' then
    return 'function · built in'
  end
  return ('function · %s:%d'):format(vim.fs.basename(info.short_src), info.linedefined)
end

---@param t table
---@return any[] keys a list's first, in order; then the others, by name
local function keys(t)
  local list = vim.tbl_keys(t)
  table.sort(list, function(a, b)
    if type(a) == 'number' and type(b) == 'number' then
      return a < b
    elseif type(a) ~= type(b) then
      return type(a) == 'number'
    end
    return tostring(a) < tostring(b)
  end)
  return list
end

--- A key as it is in a table: `name = `, `["a b"] = `, or nothing for the items of a list.
---@param k any
---@param i? integer how many items of the list came before it
---@return string
local function label(k, i)
  if k == i then
    return ''
  elseif type(k) == 'string' and k:find('^[%a_][%w_]*$') then
    return k .. ' = '
  end
  return ('[%s] = '):format(type(k) == 'string' and ('%q'):format(k) or tostring(k))
end

--- A value on one line.
---@param v any
---@param seen? table<table, true>
---@return string
function M.one(v, seen)
  if type(v) == 'string' then
    return (('%q'):format(v):gsub('\\\n', '\\n'):gsub('\t', '\\t'))
  elseif type(v) == 'function' then
    return place(v)
  elseif type(v) == 'number' and v % 1 == 0 and math.abs(v) < 2 ^ 53 then
    -- A time, say: not as 7.8e+14.
    return ('%d'):format(v)
  elseif type(v) ~= 'table' then
    return tostring(v)
  end
  local mt = getmetatable(v)
  if type(mt) == 'table' and mt.__tostring then
    -- A version range, say.
    return tostring(v)
  end
  seen = seen or {}
  if seen[v] then
    return '{ … }'
  end
  seen[v] = true
  local parts = {}
  for i, k in ipairs(keys(v)) do
    if i > 40 then
      parts[#parts + 1] = '…'
      break
    end
    parts[#parts + 1] = label(k, i) .. M.one(rawget(v, k), seen)
  end
  seen[v] = nil
  return #parts == 0 and '{}' or '{ ' .. table.concat(parts, ', ') .. ' }'
end

--- A value under its key, on one line where that fits in `width`, else a line for each thing
--- in it.
---@param key string|integer
---@param v any
---@param width integer
---@return string[]
function M.lines(key, v, width)
  local out = {}
  ---@param head string
  ---@param value any
  ---@param indent string
  ---@param seen table<table, true>
  local function add(head, value, indent, seen)
    if #out >= most then
      return
    end
    local line = indent .. head .. M.one(value)
    local deep = type(value) == 'table' and not seen[value] and next(value) ~= nil
    if not deep or vim.api.nvim_strwidth(line) <= width or M.one(value):sub(1, 1) ~= '{' then
      out[#out + 1] = line
      return
    end
    out[#out + 1] = indent .. head .. '{'
    seen[value] = true
    local plain = vim.islist(value) and not vim.iter(value):any(function(x)
      return type(x) == 'table'
    end)
    if plain then
      -- A list of tags, say: as many on a line as fit.
      local row = indent .. ' '
      for _, x in ipairs(value) do
        local item = ' ' .. M.one(x) .. ','
        if #row > #indent + 1 and vim.api.nvim_strwidth(row .. item) > width then
          out[#out + 1], row = row, indent .. ' '
        end
        row = row .. item
      end
      out[#out + 1] = row
    else
      for i, k in ipairs(keys(value)) do
        add(label(k, i), rawget(value, k), indent .. '  ', seen)
      end
    end
    seen[value] = nil
    out[#out + 1] = indent .. '}'
  end
  add(label(key), v, '', {})
  if #out > most then
    out = vim.list_slice(out, 1, most)
    out[most] = '…'
  end
  return vim.tbl_map(function(line)
    return vim.api.nvim_strwidth(line) > width and cells.fit(line, width) or line
  end, out)
end

-- Options beside the defaults -----------------------------------------------------

---@class pep.ui.Opt
---@field path string `modes.char.enabled`
---@field value any nil where you gave none
---@field default any
---@field how 'changed'|'same'|'new'|'kept'|'given' new: no default has that name; kept: you gave
---none; given: the defaults are not known

--- Whether this is a table of named options, to go into; a list or an empty one is a value.
---@param v any
---@return boolean
local function named(v)
  return type(v) == 'table' and next(v) ~= nil and not vim.islist(v) and getmetatable(v) == nil
end

---@param a any
---@param b any
---@return boolean
local function same(a, b)
  if rawequal(a, b) then
    return true
  end
  -- One that holds itself would never end: it overflows, and is not the same.
  local ok, res = pcall(vim.deep_equal, a, b)
  return ok and res
end

--- What you gave against the defaults, option by option, however deep.
---@param given table
---@param defaults? table nil: not known
---@return pep.ui.Opt[]
function M.compare(given, defaults)
  local out = {}
  ---@param path string
  ---@param g any
  ---@param d any
  ---@param known boolean whether the defaults have this one
  ---@param has boolean whether you gave it
  ---@param depth integer
  local function walk(path, g, d, known, has, depth)
    if depth < 8 and (named(g) or not has and named(d)) and (named(d) or not known) then
      local all = {}
      for _, t in ipairs({ has and g or {}, known and d or {} }) do
        for k in pairs(t) do
          all[k] = true
        end
      end
      for _, k in ipairs(keys(all)) do
        local gv, dv = has and rawget(g, k), known and rawget(d, k)
        if not has then
          gv = nil
        end
        if not known then
          dv = nil
        end
        local name = type(k) == 'string' and k or ('[%s]'):format(tostring(k))
        walk(path == '' and name or path .. '.' .. name, gv, dv, dv ~= nil, gv ~= nil, depth + 1)
      end
      return
    end
    local how = not defaults and 'given' or not has and 'kept' or not known and 'new' or same(g, d) and 'same'
    out[#out + 1] = { path = path, value = g, default = d, how = how or 'changed' }
  end
  if not named(given) and not named(defaults) then
    return out
  end
  walk('', given, defaults, named(defaults), named(given), 0)
  return out
end

-- Where a plugin keeps its defaults -------------------------------------------------

-- The names plugins give them, the surest first.
local names = {
  'defaults',
  'default_config',
  'default_options',
  'default_opts',
  'default_settings',
  'defaultOptions',
  'defaultConfig',
  'DEFAULTS',
  'DEFAULT_OPTIONS',
  'default',
}
local is_name = {}
for _, name in ipairs(names) do
  is_name[name] = true
end
-- The modules they are in, below the plugin's own.
local homes = { '', '.config', '.config.init', '.config.defaults', '.defaults', '.default', '.options', '.opts' }

---@param mod string
---@return any
local function loaded(mod)
  return package.loaded[mod]
end

--- The defaults of a loaded plugin, where it keeps them by one of the usual names: in a
--- module of its own, or as a local its setup() uses. Only looked at: nothing is loaded and
--- nothing of the plugin runs. It is what the plugin holds now, so one that writes your
--- options into its defaults has those in here too.
---@param mods string[] its modules
---@param given table what you gave it: the defaults are the ones that know most of that
---@return table? defaults
---@return string? where
function M.defaults(mods, given)
  local best, where, most_known, vague ---@type table?, string?, integer?, boolean?
  ---@param t any
  ---@param at string
  ---@param name? string what it goes by
  local function try(t, at, name)
    if type(t) ~= 'table' or t == given or not named(t) then
      return
    end
    local known = 0
    for k in pairs(given) do
      known = known + (rawget(t, k) ~= nil and 1 or 0)
    end
    if most_known == nil or known > most_known then
      best, where, most_known, vague = t, at, known, name == 'default'
    end
  end
  ---@param t table
  ---@param at string
  local function fields(t, at)
    for _, name in ipairs(names) do
      try(rawget(t, name), at .. '.' .. name, name)
    end
  end
  ---@param fn any
  ---@param at string
  local function locals(fn, at)
    if type(fn) ~= 'function' then
      return
    end
    for i = 1, 60 do
      local name, value = debug.getupvalue(fn, i)
      if not name then
        return
      elseif is_name[name] then
        try(value, at, name)
      elseif type(value) == 'table' and #name == 1 then
        -- mini.nvim's `H`, or the module itself as `M`.
        fields(value, at)
      end
    end
  end

  for _, main in ipairs(mods) do
    for _, home in ipairs(homes) do
      local at = main .. home
      local mod = loaded(at)
      if type(mod) == 'table' then
        fields(mod, at)
        if home:find('default', 1, true) then
          try(mod, at)
        end
        for _, v in pairs(mod) do
          locals(v, at)
        end
      end
    end
  end
  if vague and next(given) ~= nil and most_known == 0 then
    -- A `default` that knows none of yours is the default of something else.
    return nil
  end
  return best, where
end

return M
