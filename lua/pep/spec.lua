-- Specs: find them, normalize them, and turn them into plugin records.
-- A spec is a vim.pack.Spec. Every pep field lives in `data`, so any spec can
-- go to vim.pack.add unchanged. Fields written at the top level, lazy.nvim
-- style, are moved into `data`; when both set one, `data` wins.

local M = {}
local events = require('pep.events')
local state = require('pep.state')
local log = require('pep.log')
---@class pep.Key: vim.keymap.set.Opts
---@field [1] string lhs
---@field [2]? string|function|false rhs; omitted when the plugin maps lhs itself; false: an earlier
---spec's key is dropped, in these modes
---@field mode? string|string[] default 'n'

---@class pep.Data
---@field enabled? boolean|fun(p: pep.Plugin): boolean false: not installed, never loaded
---@field cond? boolean|fun(p: pep.Plugin): boolean false: installed and kept on disk, never loaded this session
---@field load? pep.Load default: 'trigger' with a trigger, else 'later'
---@field deps? (string|pep.Spec)[] a name like 'plenary.nvim' refers to another spec
---@field event? string|string[] "Event" or "Event pattern"; 'VeryLazy' means later, or a deadline beside others
---@field ft? string|string[]
---@field cmd? string|string[]
---@field keys? string|(string|pep.Key)[]
---@field init? fun(p: pep.Plugin) every startup, before the plugin loads
---@field build? pep.Build after install and update
---@field opts? false|table|fun(p: pep.Plugin, opts: table): table?
---@field main? string module whose setup() gets opts; guessed from the name
---@field config? boolean|fun(p: pep.Plugin, opts: table) replaces the default setup(opts) call; false: no call
---@field after? fun(p: pep.Plugin) after the plugin loaded and its config ran
---@field replay? boolean a `later` plugin's autocmds also run for files already open
---@field module? boolean false: require() of its modules does not load it
---@field dir? string a local folder to load from, which vim.pack never touches
---@field dev? boolean `dir` is the folder named like the plugin under setup()'s `dev`

---A vim.pack.Spec, with `[1]` in place of `src` and pep fields at the top level if you like.
---@class pep.Spec: vim.pack.Spec, pep.Data
---@field [1]? string `owner/repo` or any src
---@field dependencies? (string|pep.Spec)[] alias for deps
---@field commit? string becomes version
---@field tag? string becomes version
---@field branch? string becomes version
---@field lazy? boolean lazy.nvim's: false is load = 'now', true is load = 'trigger'

---@alias pep.BuildStep string|fun(p: pep.Plugin, done?: fun(ok: boolean, msg?: string))
---@alias pep.Build pep.BuildStep|pep.BuildStep[] one, or several run in order

---@alias pep.Origin { file: string, index?: integer }

---@class pep.Entry
---@field spec string|pep.Spec
---@field origin pep.Origin

local pack_fields = { src = true, name = true, version = true, data = true }

-- Fields pep reads from `data`. Trigger fields are also in `triggers`.
---@type table<string, true>
M.fields = {
  enabled = true,
  cond = true,
  load = true,
  deps = true,
  init = true,
  build = true,
  opts = true,
  main = true,
  config = true,
  after = true,
  replay = true,
  module = true,
  dir = true,
  dev = true,
}

---@type table<string, true>
M.triggers = { event = true, ft = true, cmd = true, keys = true }

---@type string[] spec files that failed to load, or have a spec that names no plugin: their
--- plugins look like strays on disk, so nothing is cleaned while there is one
M.broken = {}

--- Note a spec file as broken, until it is read again.
---@param file string
function M.broke(file)
  if not vim.list_contains(M.broken, file) then
    M.broken[#M.broken + 1] = file
  end
end

for k in pairs(M.triggers) do
  M.fields[k] = true
end

local aliases = { dependencies = 'deps' }
-- pep's order: commit beats tag beats version beats branch.
local pins = { 'commit', 'tag', 'version', 'branch' }
local loads = { now = true, later = true, now_if_args = true, later_if_args = true, trigger = true }

--- Make a custom field known, a trigger unless `opts.trigger` is false. handler.lua
--- calls this for every handler it registers; an extension, for a field of its own.
---@param name string
---@param opts? { trigger?: boolean }
function M.field(name, opts)
  M.fields[name] = true
  M.triggers[name] = not (opts and opts.trigger == false) or nil
end

--- `owner/repo` becomes a GitHub URL; anything else is a src as-is, a relative
--- path like `./repo` or `../repo` included.
---@param src string
---@return string
local function expand(src)
  if src:find('^[%w_.-]+/[%w_.-]+$') and not src:find('^%.%.?/') then
    return 'https://github.com/' .. src
  end
  return src
end

--- `commit`, `tag` and `branch` become `version`, the one field vim.pack reads.
---@param s table
---@param notes string[]
local function resolve_version(s, notes)
  -- lazy.nvim's `version = false`: follow the default branch.
  if s.version == false then
    s.version = nil
  end
  local won
  for _, k in ipairs(pins) do
    if s[k] ~= nil then
      if won then
        notes[#notes + 1] = ('sets `%s` and `%s`; using `%s`'):format(won, k, won)
      else
        won = k
      end
    end
  end
  if won then
    s.version = s[won]
  end
  s.commit, s.tag, s.branch = nil, nil, nil
  local v = s.version
  if type(v) ~= 'string' then
    return
  end
  -- vim.pack reads a string as a branch, tag or commit, never as a range. Git refs
  -- cannot hold * ^ ~ or spaces, so a string with them is a range, as in lazy.nvim.
  if v:find('[%*%^~%s<>=]') then
    local ok, range = pcall(vim.version.range, v)
    if ok and range then
      s.version = range
      return
    end
  elseif not (won == 'version' and v:find('%d%.[xX]')) then
    return
  end
  -- `1.x` can be a branch too, so it is left as written.
  local msg = 'version `%s` looks like a range, which vim.pack reads as a branch or tag; '
    .. "write vim.version.range('%s')"
  notes[#notes + 1] = msg:format(v, v)
end

---@param t table
---@return table
local function shallow(t)
  local c = {}
  for k, v in pairs(t) do
    c[k] = v
  end
  return c
end

--- Move pep fields from the top level into `data`.
---@param s table
---@return string[] notes about ignored keys
local function hoist(s)
  local data, notes = s.data or {}, {}
  s.data = data
  resolve_version(s, notes)
  -- lazy.nvim's `lazy`: false loads at startup, true only when something asks for it.
  local lazy = data.lazy
  if lazy == nil then
    lazy = s.lazy
  end
  if type(lazy) == 'boolean' then
    s.lazy, data.lazy = nil, nil
    if data.load == nil and s.load == nil then
      data.load = lazy and 'trigger' or 'now'
    end
  end
  local unknown = {}
  for k, v in pairs(s) do
    if type(k) == 'string' and not pack_fields[k] then
      local field = aliases[k] or k
      if M.fields[field] then
        if data[field] == nil then
          data[field] = v
        end
        s[k] = nil
      else
        unknown[#unknown + 1] = k
      end
    end
  end
  if data.deps == nil and data.dependencies ~= nil then
    data.deps, data.dependencies = data.dependencies, nil
  end
  table.sort(unknown)
  for _, k in ipairs(unknown) do
    notes[#notes + 1] = ('has unknown field `%s`; it is ignored'):format(k)
  end
  return notes
end

--- A spec table with `src` and every pep field in `data`, or nil without a src.
---@param s any
---@return vim.pack.Spec? spec
---@return string[]? notes
function M.normalize(s)
  if type(s) == 'string' then
    return { src = expand(s), data = {} }, {}
  end
  if type(s) ~= 'table' then
    return
  end
  -- A copy, and of its data, so your own tables stay as you wrote them: a spec
  -- table you share, or read again later, is not rearranged.
  s = shallow(s)
  if type(s.data) == 'table' then
    s.data = shallow(s.data)
  end
  if s.src == nil and type(s[1]) == 'string' then
    s.src, s[1] = expand(s[1]), nil
  end
  -- A local plugin needs no other source: its folder names it.
  local dir = s.dir or type(s.data) == 'table' and s.data.dir
  if s.src == nil and type(dir) == 'string' then
    s.src = vim.fs.normalize(dir)
  end
  if type(s.src) == 'string' and s.src ~= '' then
    return s, hoist(s)
  end
end

--- The plugin name exactly as vim.pack derives it.
---@param spec vim.pack.Spec
---@return string
function M.name(spec)
  return (spec.name or spec.src:gsub('%.git$', '')):match('[^/]+$') or ''
end

---@param data pep.Data
---@return boolean
local function has_trigger(data)
  for k in pairs(M.triggers) do
    local v = data[k]
    -- `keys = false`, as lazy.nvim configs write it, turns a trigger off.
    if v ~= nil and v ~= false and not (type(v) == 'table' and #v == 0) then
      return true
    end
  end
  return false
end

--- Whether `keys` is the only trigger, and each of its keys defines a mapping: a plugin
--- that loads on its own still gets those, so nothing in it is ignored.
---@param data pep.Data
---@return boolean
local function only_mappings(data)
  for k in pairs(M.triggers) do
    local v = data[k]
    if k ~= 'keys' and v ~= nil and v ~= false and not (type(v) == 'table' and #v == 0) then
      return false
    end
  end
  local keys = type(data.keys) == 'table' and data.keys or { data.keys } --[[@as (string|pep.Key)[] ]]
  for _, key in ipairs(keys) do
    if type(key) ~= 'table' or key[2] == nil then
      return false
    end
  end
  return true
end

---@param v any
---@return any[]
local function listed(v)
  return type(v) == 'table' and v or { v }
end

--- `keys` without those a later `{ lhs, false }` drops, and without these. It drops a key in
--- its own modes, 'n' by default; with `ft`, only for those filetypes.
---@param keys any
---@return any
local function live_keys(keys)
  local function drops(k)
    return type(k) == 'table' and type(k[1]) == 'string' and k[2] == false
  end
  if type(keys) ~= 'table' or not vim.iter(keys):any(drops) then
    return keys
  end
  --- What is left of a list.
  ---@param from any
  ---@param gone any
  ---@return any[]
  local function less(from, gone)
    return vim.tbl_filter(function(x)
      return not vim.list_contains(listed(gone), x)
    end, listed(from))
  end
  local out = {}
  for _, k in ipairs(keys) do
    if not drops(k) then
      out[#out + 1] = k
    else
      local lhs, kept = vim.keycode(k[1]), {}
      for _, x in ipairs(out) do
        local old = type(x) == 'table' and x or { x }
        if type(old[1]) ~= 'string' or vim.keycode(old[1]) ~= lhs or (k.ft and not old.ft) then
          kept[#kept + 1] = x
        else
          local modes, hit = old.mode or 'n', k.mode or 'n'
          -- Its other modes stay whole; in these, only the filetypes left.
          local rest = less(modes, hit)
          if #rest > 0 then
            kept[#kept + 1] = vim.tbl_extend('force', old, { mode = rest })
          end
          local fts = k.ft and less(old.ft, k.ft) or {}
          local both = less(modes, rest)
          if #fts > 0 and #both > 0 then
            kept[#kept + 1] = vim.tbl_extend('force', old, { mode = both, ft = fts })
          end
        end
      end
      out = kept
    end
  end
  return out
end

--- Work out `load` from the spec, and `when`, what it means this session.
---@param data pep.Data
---@param dep_only boolean
---@param notes string[]
---@return pep.Load load, pep.When when, boolean very_lazy
local function resolve_load(data, dep_only, notes)
  -- lazy.nvim's VeryLazy is the moment after startup, which is what `later` is.
  -- Dropping it leaves no trigger, so the default below makes it `later`. Beside
  -- other events it is a deadline: whichever comes first loads the plugin.
  local very_lazy = false
  if data.event == 'VeryLazy' then
    data.event = nil
    very_lazy = true
  elseif type(data.event) == 'table' then
    local n = #data.event
    data.event = vim.tbl_filter(function(e)
      return e ~= 'VeryLazy'
    end, data.event --[[@as string[] ]])
    very_lazy = #data.event < n
  end
  data.keys = live_keys(data.keys)
  local triggered = has_trigger(data)
  local load = data.load
  if load ~= nil and not loads[load] then
    notes[#notes + 1] = ('has unknown load `%s`; using the default'):format(tostring(load))
    load = nil
  end
  if load == nil then
    if triggered then
      load = 'trigger'
    elseif dep_only then
      -- A library seen only as a dependency loads when the plugin needing it does.
      load = 'trigger'
    else
      load = 'later'
    end
  elseif load ~= 'trigger' and triggered and not only_mappings(data) then
    notes[#notes + 1] = ('sets load = `%s`, so its triggers are ignored'):format(load)
  end
  if data.replay and load ~= 'later' and load ~= 'now_if_args' and load ~= 'later_if_args' then
    notes[#notes + 1] = ('sets `replay`, which only a `later` plugin uses, but its load is `%s`'):format(load)
  end
  local when = load
  if load == 'now_if_args' then
    when = vim.fn.argc(-1) > 0 and 'now' or 'later'
  end
  if load == 'later_if_args' then
    when = vim.fn.argc(-1) > 0 and 'later' or 'now'
  end
  ---@cast when pep.When
  return load, when, very_lazy and when == 'trigger'
end

--- Drop the `keys` that name no key, each with a note: handler.lua would skip them
--- without a word. A key is its lhs, or a table with the lhs first.
---@param data table the plugin's `data`, a copy of its own
---@param notes string[]
local function check_keys(data, notes)
  local keys = data.keys
  if keys == nil or keys == false then
    return
  end
  local good = {}
  for _, k in ipairs(type(keys) == 'table' and keys or { keys }) do
    if (type(k) == 'string' and k ~= '') or (type(k) == 'table' and type(k[1]) == 'string' and k[1] ~= '') then
      good[#good + 1] = k
    else
      notes[#notes + 1] = ('`keys` takes an lhs or { lhs, rhs?, mode = ... }, got %s: skipped'):format(
        vim.inspect(k, { newline = ' ', indent = '' })
      )
    end
  end
  if type(keys) == 'table' then
    -- Only the list part is read: options beside it belong inside one key's table.
    local extra = vim.tbl_filter(function(name)
      return type(name) ~= 'number'
    end, vim.tbl_keys(keys))
    if #extra > 0 then
      table.sort(extra, function(a, b)
        return tostring(a) < tostring(b)
      end)
      local msg = '`keys` is a list of keys; %s beside them is ignored: put it in a key, { lhs, %s = ... }'
      notes[#notes + 1] = msg:format(table.concat(vim.tbl_map(tostring, extra), ', '), tostring(extra[1]))
    end
  end
  data.keys = good
end

--- Whether `b` is a build pep can run: a non-empty command, a function, or a non-empty
--- list of those.
---@param b any
---@return boolean
local function good_build(b)
  local function step(x)
    return type(x) == 'function' or (type(x) == 'string' and vim.trim(x) ~= '' and x ~= ':')
  end
  if type(b) == 'table' then
    return vim.islist(b) and #b > 0 and vim.iter(b):all(step)
  end
  return step(b)
end

---@param p table
---@param spec vim.pack.Spec
---@param origin pep.Origin
---@param dep_only boolean
---@param notes string[]
local function fill(p, spec, origin, dep_only, notes)
  -- A copy: resolve_load() rewrites `event`, and a later merge needs it as you wrote it.
  p.spec, p.data, p.origin = spec, shallow(spec.data), origin
  p.src, p.version = spec.src, spec.version
  local dir = p.data.dir
  if not dir and p.data.dev then
    if M.dev_dir then
      dir = vim.fs.joinpath(M.dev_dir, p.name)
    else
      -- vim.fs.joinpath(nil, name) is `name`: a folder of whatever the cwd is.
      notes[#notes + 1] = 'sets `dev = true`, but setup() has no `dev` folder: it installs from its src'
    end
  end
  p.dir = dir and vim.fs.normalize(vim.fs.abspath(dir)) or nil
  p.dep_only = dep_only or nil
  if p.data.build ~= nil and not good_build(p.data.build) then
    notes[#notes + 1] = ('`build` takes a command, a function or a list of them, got %s: it has no build'):format(
      vim.inspect(p.data.build, { newline = ' ', indent = '' })
    )
    p.data.build = nil
  end
  check_keys(p.data, notes)
  local very_lazy
  p.load, p.when, very_lazy = resolve_load(p.data, dep_only, notes)
  p.very_lazy = very_lazy or nil
end

---@param name string
---@param origin pep.Origin
---@param notes string[]
local function report(name, origin, notes)
  for _, note in ipairs(notes) do
    events.report(('%s: `%s` %s'):format(origin.file, name, note), vim.log.levels.WARN)
  end
end

--- A dependency written as a bare name refers to another spec; anything else is a spec.
---@param d any
---@return boolean
local function is_ref(d)
  return type(d) == 'string' and not d:find('/') and not d:find(':')
end

---@type table<function, any[]> the specs' `opts` behind each combined function
local opts_parts = setmetatable({}, { __mode = 'k' })

--- Whether `opts` is a function that takes the opts so far, and so extends them.
---@param opts any
---@return boolean
local function extends(opts)
  if type(opts) ~= 'function' then
    return false
  end
  local info = debug.getinfo(opts, 'u')
  return info.isvararg or info.nparams >= 2
end

---@param p pep.Plugin
---@param opts any table or function
---@param so_far table
---@return table
local function apply_opts(p, opts, so_far)
  if type(opts) == 'function' then
    local res = opts(p, so_far)
    if res == nil or res == so_far then
      return so_far
    end
    return type(res) == 'table' and vim.tbl_deep_extend('force', so_far, res) or res
  end
  -- A copy, since the function after it may change what it is given.
  return vim.tbl_deep_extend('force', so_far, vim.deepcopy(opts))
end

--- Two specs' `opts` as one. Tables and functions that take no opts build the base, in
--- order; then functions that take opts extend it, in order, whichever file they are in.
---@param old any
---@param new any
---@return any
local function merged_opts(old, new)
  -- A spec without opts has no say: an `opts = false` before it holds.
  if new == nil then
    return old
  end
  -- `opts = false` drops what came before it, and adds nothing to what comes after.
  if new == false or old == false then
    return new
  end
  if type(old) ~= 'function' and type(new) ~= 'function' then
    if type(old) == 'table' and type(new) == 'table' then
      return vim.tbl_deep_extend('force', old, new)
    end
    return new
  end
  if old == nil then
    return new
  end
  local parts = vim.list_extend(vim.list_slice(opts_parts[old] or { old }), opts_parts[new] or { new })
  local function combined(p, given)
    local so_far = given
    for _, pass_extends in ipairs({ false, true }) do
      for _, opts in ipairs(parts) do
        if extends(opts) == pass_extends then
          so_far = apply_opts(p, opts, so_far)
        end
      end
    end
    return so_far
  end
  opts_parts[combined] = parts
  return combined
end

--- Two specs' trigger values as one list: what `old` names, then what `new` adds. A
--- value that is no string or table, `keys = false` say, is a choice, and `new` wins.
---@param old any
---@param new any
---@return any
local function merged_list(old, new)
  local function plain(v)
    return type(v) == 'string' or type(v) == 'table'
  end
  if old == nil or not plain(new) and new ~= nil then
    return new
  elseif new == nil or not plain(old) then
    return new == nil and old or new
  end
  local out = vim.list_slice(listed(old))
  for _, v in ipairs(listed(new)) do
    if not vim.iter(out):any(function(x)
      return vim.deep_equal(x, v)
    end) then
      out[#out + 1] = v
    end
  end
  return out
end

--- `new` over `old`, later values winning. `data` merges deep; `version` stays whole,
--- because a merged range object would lose its metatable.
---@param old vim.pack.Spec
---@param new vim.pack.Spec
---@return vim.pack.Spec
local function merged(old, new)
  local res = shallow(old)
  for k, v in pairs(new) do
    res[k] = v
  end
  res.data = vim.tbl_deep_extend('force', old.data, new.data)
  res.data.opts = merged_opts(old.data.opts, new.data.opts)
  for k in pairs(M.triggers) do
    res.data[k] = merged_list(old.data[k], new.data[k])
  end
  return res
end

---@class pep.Batch
---@field added pep.Plugin[] new records, deps before dependents
---@field touched pep.Plugin[] new records and merged ones, each once
---@field respecced pep.Plugin[] merged while pending, armed by the old spec

---@param list pep.Plugin[]
---@param p pep.Plugin
local function add_once(list, p)
  if not vim.list_contains(list, p) then
    list[#list + 1] = p
  end
end

--- Apply another spec of a plugin that already has a record.
---@param p pep.Plugin
---@param spec vim.pack.Spec
---@param e pep.Entry
---@param dep_of? string
---@param deps string[]
---@param batch pep.Batch
local function merge_into(p, spec, e, dep_of, deps, batch)
  -- `deps = { 'owner/repo' }` only names the plugin, and must not undo a fork's `src`.
  if dep_of and next(spec.data) == nil and spec.version == nil then
    return
  end
  -- A failed install never started loading: the new spec gets another try, like a disabled one.
  local retry = p.state == 'failed' and p.failed_in == 'install'
  if p.state ~= 'registered' and p.state ~= 'pending' and p.state ~= 'disabled' and not retry then
    local msg = '%s: `%s` already started loading; this spec applies on restart'
    events.report(msg:format(e.origin.file, p.name), vim.log.levels.WARN)
    return
  end
  -- A spec nested in `deps` extends the plugin's own, whichever file is read first.
  local own_arrives_last = p.dep_only and not dep_of
  local combined = own_arrives_last and merged(spec, p.spec) or merged(p.spec, spec)
  fill(p, combined, e.origin, p.dep_only == true and dep_of ~= nil, {})
  -- Added, never replaced: a dropped dependency with no trigger of its own would never load.
  for _, name in ipairs(deps) do
    if not vim.list_contains(p.deps, name) then
      p.deps[#p.deps + 1] = name
    end
  end
  add_once(batch.touched, p)
  if p.state == 'pending' then
    add_once(batch.respecced, p)
  elseif p.state == 'disabled' or retry then
    p.err = nil
    state.set(p, 'registered')
    add_once(batch.added, p)
  end
end

---@param e pep.Entry
---@param dep_of? string
---@param batch pep.Batch
---@return pep.Plugin?
local function make(e, dep_of, batch)
  local spec, notes = M.normalize(e.spec)
  if not spec then
    M.broke(e.origin.file)
    events.report(('%s: a spec without `src`'):format(e.origin.file), vim.log.levels.ERROR)
    return
  end
  ---@cast notes string[]
  local name = M.name(spec)
  -- The name is a folder under vim.pack's: '.' or '..' would be that folder or its parent.
  if name == '' or name == '.' or name == '..' or name:find('[/\\]') then
    M.broke(e.origin.file)
    local msg = '%s: `%s` is no plugin name (from `%s`)'
    events.report(msg:format(e.origin.file, name, spec.src), vim.log.levels.ERROR)
    return
  end
  report(name, e.origin, notes)

  -- Deps first, so they come before their dependents in the list and in vim.pack.add.
  local deps = {}
  for _, d in ipairs(spec.data.deps or {}) do
    if is_ref(d) then
      deps[#deps + 1] = d
    else
      local dp = make({ spec = d, origin = e.origin }, name, batch)
      if dp then
        deps[#deps + 1] = dp.name
      end
    end
  end

  local p = state.plugins[name]
  if p then
    log.debug('spec', '%s: merged with its spec from %s (state %s)', name, p.origin and p.origin.file or '?', p.state)
    merge_into(p, spec, e, dep_of, deps, batch)
    return p
  end

  -- fill() and state.add() set the rest.
  ---@diagnostic disable-next-line: missing-fields
  p = { name = name, deps = deps }
  fill(p, spec, e.origin, dep_of ~= nil, {})
  state.add(p --[[@as pep.Plugin]])
  batch.added[#batch.added + 1] = p
  batch.touched[#batch.touched + 1] = p
  return p
end

--- Turn entries into plugin records, merging specs of the same name. Names already
--- registered are not in `added`; those merged while pending are in `respecced`.
---@param entries pep.Entry[]
---@return pep.Plugin[] added in declaration order, deps before dependents
---@return pep.Plugin[] respecced
function M.register(entries)
  local batch = { added = {}, touched = {}, respecced = {} }
  for _, e in ipairs(entries) do
    make(e, nil, batch)
  end
  if log.debug_on then
    -- A plugin some spec names only as a dependency is registered like any other.
    local deps = #vim.tbl_filter(function(p)
      return p.dep_only == true
    end, batch.touched)
    log.debug('spec', 'register: %d specs, %d dependencies: %d plugins', #entries, deps, #batch.touched)
  end
  for _, p in ipairs(batch.touched) do
    -- Now every spec is in: an earlier one's load may not hold any more.
    local notes = {}
    fill(p, p.spec, p.origin, p.dep_only == true, notes)
    report(p.name, p.origin, notes)
    log.debug(
      'spec',
      '%s: load %s (when %s)%s%s from %s%s',
      p.name,
      p.load,
      p.when,
      #p.deps > 0 and (', deps ' .. table.concat(p.deps, ', ')) or '',
      p.dir and (', dir ' .. p.dir) or '',
      p.origin and p.origin.file or '?',
      p.dep_only and ', only as a dependency' or ''
    )
    -- Bare-name deps can point at a spec declared later, so they are checked last.
    for i = #p.deps, 1, -1 do
      if not state.plugins[p.deps[i]] then
        events.report(('`%s` depends on `%s`, which no spec declares'):format(p.name, p.deps[i]), vim.log.levels.WARN)
        table.remove(p.deps, i)
      end
    end
  end
  log.debug('spec', 'register: %d added, %d respecced', #batch.added, #batch.respecced)
  return batch.added, batch.respecced
end

---@param value any
---@return boolean
local function is_single(value)
  return type(value) == 'string'
    or value.src ~= nil
    or value.dir ~= nil
    or (type(value[1]) == 'string' and value[2] == nil)
end

---@param out pep.Entry[]
---@param value any a spec, a list of specs, or a src string
---@param origin pep.Origin
---@param root? string the spec root a file came from; nil for inline specs and add()
local function push(out, value, origin, root)
  if events.has('Collect') then
    value = events.emit('Collect', { value = value, origin = origin, root = root }).value
  end
  if type(value) ~= 'table' and type(value) ~= 'string' then
    error(('%s: expected a spec or a list of specs'):format(origin.file), 0)
  end
  if is_single(value) then
    out[#out + 1] = { spec = value, origin = origin }
    return
  end
  for i, s in ipairs(value) do
    out[#out + 1] = { spec = s, origin = { file = origin.file, index = i } }
  end
end

--- Spec files under a root, sorted: a module path like 'plugins' or a directory.
--- A module path is read from your config's lua/ folder only, not the runtimepath:
--- a plugin there may ship a lua/plugins/ of its own, for lazy.nvim.
---@async
---@param root string
---@return string[]
local function files(root)
  local async = require('pep.async')
  local res
  if root:find('^[/~.]') then
    res = async.files(vim.fs.normalize(root), '.lua')
  else
    local base = vim.fs.joinpath(vim.fn.stdpath('config') --[[@as string]], 'lua', (root:gsub('%.', '/')))
    res = async.files(base, '.lua')
    if async.stat(base .. '.lua') then
      res[#res + 1] = base .. '.lua'
    end
  end
  table.sort(res)
  log.debug('spec', 'root %s: %d files', root, #res)
  return res
end

--- Roots as one flat list. `import` names more roots, the lazy.nvim way: on the list,
--- `{ import = 'plugins' }` or `{ import = { 'plugins', 'lang' } }`, or as an item of it
--- beside other roots and inline specs. Imported roots come first, then the items.
---@param roots string|table
---@param origin pep.Origin
---@return (string|table)[]
local function flatten(roots, origin)
  if type(roots) == 'string' then
    return { roots }
  end
  local out = {}
  local function import(value)
    local list = type(value) == 'string' and { value } or value
    if type(list) ~= 'table' then
      local msg = '%s: `import` takes a module path or a list of them, got %s'
      return events.report(msg:format(origin.file, type(value)), vim.log.levels.ERROR)
    end
    for _, r in ipairs(list) do
      out[#out + 1] = r
    end
  end
  if roots.import ~= nil then
    import(roots.import)
  end
  for _, r in ipairs(roots) do
    -- An import, not a spec: it names no plugin of its own.
    if type(r) == 'table' and r.import ~= nil and r[1] == nil and r.src == nil and r.dir == nil then
      import(r.import)
    else
      out[#out + 1] = r
    end
  end
  return out
end

--- Log how many specs and dependencies each file gave, then all of them. Every plugin
--- counts once, so the files add up to the total: a dependency that has a spec of its own
--- is not counted as one, and one that several files name counts for the first of them.
---@param entries pep.Entry[]
---@param sources { file: string, inline?: boolean }[] what was read, in order
local function log_counts(entries, sources)
  local own, specs, deps = {}, {}, {} ---@type table<string, true>, table<string, integer>, table<string, integer>
  local plugins, all_deps = 0, 0
  local read = {} ---@type { spec: vim.pack.Spec, file: string }[]
  for _, e in ipairs(entries) do
    local file = e.origin and e.origin.file or '?'
    specs[file] = (specs[file] or 0) + 1
    local s = M.normalize(e.spec)
    if s then
      read[#read + 1] = { spec = s, file = file }
      local name = M.name(s)
      if not own[name] then
        own[name], plugins = true, plugins + 1
      end
    end
  end
  local seen = {} ---@type table<string, true>
  ---@param spec vim.pack.Spec
  ---@param file string
  local function walk(spec, file)
    for _, d in ipairs(spec.data.deps or {}) do
      local s = not is_ref(d) and M.normalize(d)
      if s then
        local name = M.name(s)
        if not own[name] and not seen[name] then
          seen[name] = true
          deps[file], all_deps = (deps[file] or 0) + 1, all_deps + 1
        end
        walk(s, file)
      end
    end
  end
  for _, x in ipairs(read) do
    walk(x.spec, x.file)
  end
  local logged = {}
  for _, src in ipairs(sources) do
    -- Several inline roots come from one file: one line for them.
    if not logged[src.file] then
      logged[src.file] = true
      local what = src.inline and 'inline specs from ' or ''
      log.debug('spec', '%s%s: %d specs, %d dependencies', what, src.file, specs[src.file] or 0, deps[src.file] or 0)
    end
  end
  log.debug('spec', 'collect: %d specs, %d dependencies: %d plugins', #entries, all_deps, plugins + all_deps)
end

--- Read every spec under `roots`. A table root is a spec or a list of them, taken as-is.
--- One root can be given bare: `specs = 'plugins'`; `import` names roots too. Files are
--- read in the task, so only roots that name files ever yield.
---@async
---@param roots string|(string|table)[]|{ import?: string|string[] }
---@param origin pep.Origin where inline tables come from
---@return pep.Entry[]
function M.collect(roots, origin)
  local out, sources = {}, {}
  roots = flatten(roots, origin)
  log.debug('spec', 'collect: %d roots', #roots)
  for _, root in ipairs(roots) do
    if type(root) == 'table' then
      sources[#sources + 1] = { file = origin and origin.file or '?', inline = true }
      push(out, root, origin)
    else
      local list = files(root)
      local texts = require('pep.async').read_all(list)
      for i, file in ipairs(list) do
        M.broken = vim.tbl_filter(function(f)
          return f ~= file
        end, M.broken)
        -- Read and loaded, not required: package.loaded never holds a stale copy when
        -- the specs are read again.
        local chunk, err
        if texts[i] then
          chunk, err = require('pep.cache').compile(file, texts[i])
        else
          err = ('%s: cannot read it'):format(file)
        end
        local ok, res = chunk ~= nil, err
        if chunk then
          ok, res = pcall(chunk)
        end
        if ok then
          ok, res = pcall(push, out, res, { file = file }, root)
        end
        if ok then
          sources[#sources + 1] = { file = file }
        else
          log.debug('spec', '%s: broken: %s', file, tostring(res))
          M.broke(file)
          events.report(tostring(res), vim.log.levels.ERROR)
        end
      end
    end
  end
  if events.has('Collected') then
    out = events.emit('Collected', { entries = out, origin = origin }).entries
  end
  if log.debug_on then
    log_counts(out, sources)
  end
  return out
end

return M
