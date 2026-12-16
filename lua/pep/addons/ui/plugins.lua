-- The Plugins view: a row for each plugin, in load order.
--   ● hlchunk.nvim fe5b1c2 ↯ event BufReadPost BufNewFile → 7.7ms ━━━━───
-- its state as an icon, name, commit, what loads it (what did is underlined), and how long
-- that took beside the slowest. While pep works on it a word says with what, and the last two
-- how far that is: always a bar, and a percent where that is known.
--
-- The first line says which of them show, and how many those are: all, or one of `filters`.
-- Of those, what asks to be seen comes first, each kind under a line that names it: what pep
-- works on now (Working) and what has an update (Updates). The rest follow, under Load order.
-- With none of those, no lines. While a batch of installs runs (batch.lua), its plugins are
-- under Working or Installed, as far as they are, and say nothing of how they load until all
-- of them are in. The newest in is the first under Installed, and the cursor follows it until
-- you move it. Then the rows turn, one by one, to what they are now: see batch.lua.
--
-- Open, its details hang below it: what pep does with it step by step, and where it is from.

local cells = require('pep.addons.ui.cells')
local disk = require('pep.disk')
local handler = require('pep.handler')
local batch = require('pep.addons.ui.batch')

local M = { name = 'Plugins', numbered = true }

-- What loads a plugin, in the order that happens.
---@type { [1]: string, [2]: string, [3]: string }[] kind, icon, highlight
M.kinds = {
  { 'now', '»', 'PepNow' },
  { 'later', '◷', 'PepLater' },
  { 'cmd', '❯', 'PepCmd' },
  { 'keys', '⌨', 'PepKeys' },
  { 'event', '↯', 'PepEvent' },
  { 'ft', '◆', 'PepFt' },
}
local kinds = M.kinds
local place = {} ---@type table<string, integer>
for i, k in ipairs(kinds) do
  place[k[1]] = i
end
-- After those: triggers of a handler you added, what only a dependent loads, what is off. Of
-- those, the ones you can still load come first.
local other, alone, off = #kinds + 1, #kinds + 2, #kinds + 3

-- Order -----------------------------------------------------------------------

--- Its triggers, read from its spec where pep has not: a plugin that is off.
---@param p pep.Plugin
---@return table<string, any[]>
function M.triggers(p)
  if p.triggers or p.when ~= 'trigger' then
    return p.triggers or {}
  end
  local copy = setmetatable({}, { __index = p })
  handler.parse(copy)
  return copy.triggers or {}
end

--- Where its own spec puts it.
---@param p pep.Plugin
---@return integer
local function own_place(p)
  if p.state == 'disabled' then
    return p.reason == 'enabled' and off + 1 or off
  elseif p.when ~= 'trigger' then
    return place[p.when] or other
  end
  local first = alone
  for kind in pairs(M.triggers(p)) do
    first = math.min(first, place[kind] or other)
  end
  return first
end

--- Plugins in load order: those that loaded, as they did, then the rest as they will: now,
--- later, then by trigger. A dependency loads right before the first that needs it, whatever
--- its own spec says.
---@param list pep.Plugin[]
---@return pep.Plugin[]
---@return table<string, integer> at by name: with what it loads, as `place`
function M.sorted(list)
  local at, by_name, index = {}, {}, {}
  for i, p in ipairs(list) do
    at[p.name], by_name[p.name], index[p.name] = own_place(p), p, i
  end
  local function pull(p)
    for _, name in ipairs(p.deps or {}) do
      local d = by_name[name]
      if d and d.state ~= 'disabled' and at[name] > at[p.name] then
        at[name] = at[p.name]
        pull(d)
      end
    end
  end
  for _, p in ipairs(list) do
    if p.state ~= 'disabled' then
      pull(p)
    end
  end
  local res = vim.list_slice(list)
  table.sort(res, function(a, b)
    if (a.state == 'loaded') ~= (b.state == 'loaded') then
      return a.state == 'loaded'
    elseif a.state == 'loaded' and a.order ~= b.order then
      return (a.order or math.huge) < (b.order or math.huge)
    end
    if at[a.name] ~= at[b.name] then
      return at[a.name] < at[b.name]
    end
    local ra, rb = a.rank or math.huge, b.rank or math.huge
    if ra ~= rb then
      return ra < rb
    end
    return index[a.name] < index[b.name]
  end)
  return res, at
end

-- Filters ---------------------------------------------------------------------

---@class pep.ui.Filter
---@field name string
---@field none string what it says when it has none
---@field has fun(p: pep.Plugin, at: integer): boolean at: with what it loads, as `place`

-- What the Plugins view shows, in the order you go through them. Now, Later, Trigger and Off
-- have each plugin once: one only others need is with the first that does.
---@type pep.ui.Filter[]
M.filters = {
  {
    name = 'All',
    none = 'No plugins yet: your specs list none.',
    has = function()
      return true
    end,
  },
  {
    name = 'Loaded',
    none = 'None has loaded yet.',
    has = function(p)
      return p.state == 'loaded'
    end,
  },
  {
    name = 'Waiting',
    none = 'None waits: all that are on have loaded.',
    has = function(p)
      return p.state ~= 'loaded' and p.state ~= 'disabled'
    end,
  },
  {
    name = 'Off',
    none = 'None is off.',
    has = function(p)
      return p.state == 'disabled'
    end,
  },
  {
    name = 'Now',
    none = 'None loads at startup.',
    has = function(p, at)
      return p.state ~= 'disabled' and at == place.now
    end,
  },
  {
    name = 'Later',
    none = 'None loads right after startup.',
    has = function(p, at)
      return p.state ~= 'disabled' and at == place.later
    end,
  },
  {
    name = 'Trigger',
    none = 'None waits for a trigger.',
    has = function(p, at)
      return p.state ~= 'disabled' and at ~= place.now and at ~= place.later
    end,
  },
}

-- Columns -----------------------------------------------------------------------

---@param p pep.Plugin
---@return string icon, string word, string hl
function M.status(p)
  if p.activity then
    return cells.spinner(), p.activity, 'PepBusy'
  elseif p.state == 'failed' then
    return '✗', 'failed', 'PepFailed'
  elseif p.state == 'disabled' then
    if p.reason == 'enabled' then
      return '⊘', 'disabled', 'PepOff'
    end
    if p.reason == 'cond' then
      return '⊗', 'cond off', 'PepCond'
    end
    return '◌', 'not needed', 'PepCond'
  elseif p.deleted then
    return '×', 'deleted', 'PepFailed'
  elseif p.state == 'loading' then
    return cells.spinner(), 'loading', 'PepBusy'
  elseif p.state == 'loaded' then
    return '●', 'loaded', 'PepLoaded'
  end
  return '○', p.state == 'registered' and 'queued' or 'waiting', 'PepWaiting'
end

---@param p pep.Plugin
---@return string
local function name_hl(p)
  if p.state == 'disabled' then
    return p.reason == 'enabled' and 'PepOffName' or 'PepCondName'
  end
  return p.state == 'loaded' and 'PepName' or 'PepNameWaiting'
end

---@param p pep.Plugin
---@param updates table<string, pep.Update>
---@return { [1]: string, [2]: string? }[]
local function commit(p, updates)
  if p.dir then
    return { { 'local', 'PepDim' } }
  end
  local rev = disk.rev(p)
  if not rev then
    return { { '—', 'PepTrack' } }
  end
  local u = updates[p.name]
  return {
    { rev:sub(1, 7), p.state == 'disabled' and 'PepOff' or 'PepCommit' },
    { u and (u.commits > 0 and (' ↑%d'):format(u.commits) or ' ↓') or '', 'PepUpdate' },
  }
end

--- What the plugin is at now, where what loads it would be: the last thing its build
--- said, where it comes from, where an update takes it.
---@param p pep.Plugin
---@param updates table<string, pep.Update>
---@return { [1]: string, [2]: string? }[]
local function doing(p, updates)
  if p.activity == 'building' then
    local last = p.build_log and p.build_log[#p.build_log]
    return { { last and vim.trim(last) or 'its build runs', 'PepDim' } }
  end
  local u = updates[p.name]
  if p.activity == 'updating' and u then
    return { { ('%s → %s'):format(u.from:sub(1, 7), u.to:sub(1, 7)), 'PepDim' } }
  end
  local src = (p.src or ''):gsub('^https://github%.com/', ''):gsub('%.git$', '')
  return { { src, 'PepDim' } }
end

--- What loads it, with what did underlined.
---@param p pep.Plugin
---@param needed_by table<string, string[]>
---@param plain? boolean only what would load it: nothing of what did
---@return { [1]: string, [2]: string? }[]
local function loads(p, needed_by, plain)
  if p.state == 'failed' then
    -- Without the file it came from: the log has that.
    local line = (p.err or 'it did not say why'):match('[^\n]*'):gsub('%S+:%d+: ', '')
    return { { line, 'PepFailed' } }
  elseif p.state == 'disabled' then
    if p.reason == 'cond' then
      return { { 'cond is false', 'PepCond' }, { ' · installed, L loads it', 'PepDim' } }
    elseif p.reason == 'unneeded' then
      -- Only plugins that are off need it: its icon says so.
      return {}
    end
    return { { 'enabled = false', 'PepOff' } }
  end

  local parts = {}
  local did = not plain and p.state == 'loaded' and p.reason or nil
  local fired = false
  if p.when ~= 'trigger' then
    local k = kinds[place[p.when]]
    if k then
      fired = did == k[1]
      parts = { { k[2] .. ' ', k[3] }, { k[1], fired and 'PepFired' or k[3] } }
      if p.load ~= p.when then
        parts[#parts + 1] = { ' ' .. p.load, 'PepDim' }
      end
    end
  else
    local all = M.triggers(p)
    local shown = vim.list_slice(kinds)
    for kind in vim.spairs(all) do
      if not place[kind] then
        shown[#shown + 1] = { kind, '◇', 'PepEvent' }
      end
    end
    for _, k in ipairs(shown) do
      local values = all[k[1]]
      if values then
        parts[#parts + 1] = { (#parts > 0 and ' ' or '') .. k[2] .. ' ' .. k[1], k[3] }
        for _, v in ipairs(values) do
          v = type(v) == 'table' and v.lhs or tostring(v)
          -- A filetype waits as the event `FileType lua`.
          local it = did == (k[1] == 'ft' and 'event ' or k[1] .. ' ') .. v
          fired = fired or it
          parts[#parts + 1] = { ' ' }
          parts[#parts + 1] = { (v:gsub('^FileType ', '')), it and 'PepFired' or 'PepText' }
        end
      end
    end
  end

  local names = needed_by[p.name]
  local by = did and did:match('^dep of (.+)$')
  local gap = #parts > 0 and ' ' or ''
  if by or (#parts == 0 and not did and names) then
    -- Every plugin it is a dependency of, with the one that loaded it underlined.
    parts[#parts + 1] = { gap .. '↳ dep:', 'PepDep' }
    for i, name in ipairs(names or { by }) do
      parts[#parts + 1] = { i > 1 and ', ' or ' ', 'PepText' }
      parts[#parts + 1] = { name, name == by and 'PepFired' or 'PepText' }
    end
  elseif #parts == 0 and not did then
    parts = { { '↳ ', 'PepDep' }, { 'when asked', 'PepText' } }
  elseif did and not fired then
    -- Something else came first: a require(), you.
    parts[#parts + 1] = { gap .. '↳ ', 'PepDep' }
    parts[#parts + 1] = { did == 'command' and ':Pep load' or did, 'PepFired' }
  end
  return parts
end

---@param ms number
---@return string
function M.speed(ms)
  return ms < 10 and 'PepFast' or ms < 30 and 'PepMedium' or 'PepSlow'
end

---@param n number
---@return string
function M.ms(n)
  return n >= 1000 and ('%.2fs'):format(n / 1000) or ('%.1fms'):format(n)
end

--- How far what pep does with it is, as a percent. Nil where nothing tells.
---@param p pep.Plugin
---@return integer?
function M.far(p)
  if p.activity then
    -- vim.pack marks all it will install at once, and most then wait their turn.
    return p.percent or p.activity == 'installing' and 0 or nil
  end
  -- It loads: its dependencies, then packadd, what it loads with, after.
  local done, total = 0, 0
  for _, name in ipairs(p.deps or {}) do
    local d = require('pep').plugin(name)
    total = total + 1
    done = done + (d and d.state == 'loaded' and 1 or 0)
  end
  local from ---@type integer?
  for i, t in ipairs(M.tasks(p)) do
    from = from or t.name:find('^packadd') and i or nil
    if from then
      total = total + 1
      done = done + (t.how == 'done' and 1 or 0)
    end
  end
  return math.floor(100 * done / total)
end

-- Details -----------------------------------------------------------------------

---@alias pep.ui.Task { name: string, how: 'default'|'working'|'done'|'failed', ms?: number }

--- What pep does with a plugin from its spec to loaded, and how far that is.
---@param p pep.Plugin
---@return pep.ui.Task[]
function M.tasks(p)
  local steps = p.steps or {}
  local loaded = p.state == 'loaded'

  --- One part of its load. One with nothing to run is done when what comes after it is.
  ---@param name string
  ---@param over boolean
  local function part(name, over)
    local s = steps[name]
    if p.step == name then
      return 'working'
    elseif s then
      return s.ok and 'done' or 'failed', s.ms
    end
    return over and 'done' or 'default'
  end

  local list = {} ---@type pep.ui.Task[]
  local function add(name, how, ms)
    list[#list + 1] = { name = name, how = how, ms = ms }
  end

  -- It has a record, so its spec was read.
  add('Register', 'done')
  add('Normalize', 'done')

  local on_disk = p.path ~= nil and not p.deleted
  local installing = p.activity == 'installing' or p.activity == 'updating'
  local not_installed = p.state == 'failed' and p.failed_in == 'install'
  add('Install', installing and 'working' or not_installed and 'failed' or on_disk and 'done' or 'default')

  if p.data.build then
    local how = on_disk and not installing and 'done' or 'default'
    if p.activity == 'building' then
      how = 'working'
    elseif p.built then
      how = p.built.ok and 'done' or 'failed'
    end
    add('Build', how, p.activity ~= 'building' and p.built and p.built.ms or nil)
  end

  local armed = p.state == 'pending' or p.state == 'loading' or loaded or p.failed_in == 'load'
  add('Init', part('init', armed))
  add('packadd (rtp)', part('packadd', loaded))

  -- What it loads with: its config, its opts, or nothing but what triggered it.
  local with = p.data.config and 'config' or p.data.opts and 'opts' or nil
  if not with then
    local first ---@type string?
    for kind in pairs(M.triggers(p)) do
      first = (not first or (place[kind] or other) < (place[first] or other)) and kind or first
    end
    with = p.when ~= 'trigger' and p.when or first or 'dep'
  end
  local how, ms = part('config', loaded)
  local opts, opts_ms = part('opts', loaded)
  if opts == 'working' or opts == 'failed' then
    how = opts
  elseif p.state == 'failed' and p.failed_in == 'load' then
    -- Failed with no part that did: a dependency, or opts that are no table.
    local told = vim.iter(pairs(steps)):any(function(_, s) ---@param s pep.Step
      return not s.ok
    end)
    how = not told and 'failed' or how
  end
  add(('Load (%s)'):format(with), how, (ms or opts_ms) and (ms or 0) + (opts_ms or 0) or nil)
  add('After', part('after', loaded))
  return list
end

local task_looks = {
  default = { '○', 'PepOff', 'PepOff' },
  done = { '●', 'PepLoaded', 'PepNameWaiting' },
  failed = { '✗', 'PepFailed', 'PepFailed' },
}

---@param path string
---@return string
local function short(path)
  return vim.fn.fnamemodify(path, ':~')
end

--- The rows below an open plugin.
---@param p pep.Plugin
---@param ctx pep.Ctx
---@return pep.Row[]
local function details(p, ctx)
  local rows, indent = {}, 12

  ---@param label string
  ---@return pep.Row
  local function line(label)
    ---@type pep.Row
    local row = { plugin = p, id = ('%s/%d'):format(p.name, #rows + 1), skip = true, fold = p.name, open = true }
    row[1], row[2] = { '   │ ', 'PepTrack' }, { cells.fit(label, indent - 5 + 3), 'PepDim' }
    rows[#rows + 1] = row
    return row
  end

  -- Tasks, over as many lines as they need.
  local row, used = line('tasks:'), indent + 3
  for _, t in ipairs(M.tasks(p)) do
    local look = task_looks[t.how] or { cells.spinner(), 'PepBusy', 'PepBusy' }
    local parts = { { look[1] .. ' ', look[2] }, { t.name, look[3] } }
    if t.ms and t.ms >= 0.05 then
      parts[3] = { ' ' .. M.ms(t.ms), 'PepDim' }
    end
    local w = cells.width(parts) + 2
    if used + w > ctx.width and used > indent + 3 then
      row, used = line(''), indent + 3
    end
    used = used + w
    vim.list_extend(row, parts)
    row[#row + 1] = { '  ' }
  end

  ---@param label string
  ---@param text? string
  ---@param hl? string
  local function field(label, text, hl)
    local r = line(label .. ':')
    local part = text and text ~= '' and { text, hl or 'PepText' } or { '—', 'PepOff' }
    vim.list_extend(r, cells.clip({ part }, ctx.width - cells.width(r) - 1))
  end
  if p.state == 'failed' then
    field('error', (p.err or 'it did not say why'):match('[^\n]*'), 'PepFailed')
  end
  field('load', p.order and '#' .. p.order or 'not loaded', p.order and 'PepName' or 'PepDim')
  field('dir', p.path and not p.deleted and short(p.path) or nil)
  field('url', p.dir and 'local' or p.src)
  local o = p.origin
  field('origin', o and short(o.file) .. (o.index and ('  (spec %d)'):format(o.index) or ''))
  local version = p.version
  field('version', version ~= nil and tostring(version) or nil)
  local at = ctx.at(p)
  field('tag', at and table.concat(at.tags, ', ') or '…', 'PepUpdate')
  field('branch', at == nil and '…' or at and at.branch, 'PepLater')
  field('commit', p.path and not p.deleted and disk.rev(p) or nil, 'PepCommit')
  -- What a get told.
  local got = p.got
  if got then
    local to = got.rev_to
    field('target', to and (to == got.rev and 'up to date' or to), to ~= got.rev and 'PepUpdate' or nil)
    field('branches', got.branches and table.concat(got.branches, ', '), 'PepLater')
    field('tags', got.tags and table.concat(got.tags, ', '), 'PepUpdate')
  end
  return rows
end

-- The view ----------------------------------------------------------------------

--- Which plugins show and how many, what asks for you (failed, or with an update), and what
--- pep is doing as a whole.
---@param filter pep.ui.Filter
---@param shown integer
---@param list pep.Plugin[] all of them
---@param updates table<string, pep.Update>
---@return pep.Row
local function summary(filter, shown, list, updates)
  local failed = #vim.tbl_filter(function(p)
    return p.state == 'failed'
  end, list)
  -- Between the keys that change it, and always as wide, so what follows stays put.
  local widest = #'Waiting ' + #tostring(#list)
  ---@type pep.Row
  local row = {
    { '   ' },
    { 'h ', 'PepUpdate' },
    { '‹ ', 'PepDim' },
    { filter.name .. ' ', 'PepSection' },
    { tostring(shown), 'PepName' },
    { ' ›', 'PepDim' },
    { ' l', 'PepUpdate' },
    { (' '):rep(widest - #filter.name - 1 - #tostring(shown) + 3) },
  }
  local function add(count, icon, word, hl)
    if count > 0 then
      row[#row + 1] = { icon .. ' ', hl }
      row[#row + 1] = { tostring(count), hl }
      row[#row + 1] = { (' %s   '):format(word), 'PepText' }
    end
  end
  add(failed, '✗', 'failed', 'PepFailed')
  add(vim.tbl_count(updates), '↑', 'to update', 'PepUpdate')

  local pep = require('pep')
  local now = pep.progress and pep.progress()
  if now then
    local what = now.total > 1 and (' %s %d/%d '):format(now.kind, now.done, now.total) or (' %s '):format(now.kind)
    row[#row + 1] = { cells.spinner() .. what, 'PepBusy' }
    if now.percent then
      vim.list_extend(row, cells.bar(now.percent / 100, 16, 'PepBusy'))
      row[#row + 1] = { (' %d%%'):format(now.percent), 'PepBusy' }
    end
  end
  return row
end

---@return integer
function M.count()
  return #require('pep').plugins()
end

--- Every row.
---@param ctx pep.Ctx
---@return pep.Row[]
function M.rows(ctx)
  local width = ctx.width
  local pep = require('pep')
  local all, at = M.sorted(pep.plugins())
  local updates = pep.updates and pep.updates() or {}
  local filter = M.filters[ctx.filter]
  local list = vim.tbl_filter(function(p)
    return filter.has(p, at[p.name])
  end, all)
  local rows = { summary(filter, #list, all, updates) }
  if #list == 0 then
    rows[2] = { { '   ' .. (#all == 0 and M.filters[1].none or filter.none), 'PepDim' } }
    return rows
  end

  local slowest, needed_by = 0, {}
  for _, p in ipairs(all) do
    slowest = math.max(slowest, p.load_ms or 0)
    for _, name in ipairs(p.state ~= 'disabled' and p.deps or {}) do
      needed_by[name] = needed_by[name] or {}
      table.insert(needed_by[name], p.name)
    end
  end

  -- What asks to be seen first, each kind together, in load order within it.
  local groups = { {}, {}, {}, {} } ---@type pep.Plugin[][] working, installed, updates, the rest
  local installed = {} ---@type table<string, true> in the batch under way, and in
  for _, p in ipairs(list) do
    local busy = p.activity or p.state == 'loading'
    local g = 4
    if batch.has(p.name) and p.state ~= 'failed' then
      -- Its load is no news until the batch is done: it stays where it is.
      g = p.activity and 1 or 2
    elseif batch.hidden(p.name) and not p.activity then
      -- Waits its turn, loading or not.
      g = 4
    elseif busy then
      g = 1
    elseif updates[p.name] then
      g = 3
    end
    -- Its batch is over and it waits its turn: where it is now, as it was in the batch.
    installed[p.name] = (g == 2 or g == 4 and batch.hidden(p.name)) or nil
    table.insert(groups[g], p)
  end
  -- The newest in first, right under what still installs, where you are looking; the cursor
  -- goes to it (row.follow). Before any is in, to the first that installs.
  local index = {} ---@type table<string, integer>
  for i, p in ipairs(groups[2]) do
    index[p.name] = i
  end
  table.sort(groups[2], function(a, b)
    local fa, fb = batch.finished(a.name) or 0, batch.finished(b.name) or 0
    if fa ~= fb then
      return fa > fb
    end
    return index[a.name] < index[b.name]
  end)
  local follow = batch.on() and (groups[2][1] or groups[1][1]) or nil
  local lead = batch.lead()
  for _, p in ipairs(lead and list or {}) do
    follow = p.name == lead and p or follow
  end
  local headed = #groups[4] < #list
  local heads = {
    { 'Working', 'PepBusy' },
    { 'Installed', 'PepLoaded' },
    { 'Updates', 'PepUpdate' },
    { 'Load order', 'PepSection' },
  }
  list = {}
  local first = {} ---@type table<integer, integer> where each group begins in `list`
  for g, these in ipairs(groups) do
    first[#list + 1] = #these > 0 and g or nil
    vim.list_extend(list, these)
  end

  -- One after the other, a space between. What loads a plugin is cut where that would push
  -- its time off the window; in a narrow one the bar goes first, then the commit.
  local bar_cells = width >= 92 and 16 or width >= 72 and 8 or 0
  for i, p in ipairs(list) do
    local g = first[i]
    if headed and g then
      local n = #groups[g]
      rows[#rows + 1] = {
        skip = true,
        { '   ' },
        { heads[g][1], heads[g][2] },
        { ' ' .. n, 'PepDim' },
        { g == 3 and '   u updates one, U all' or '', 'PepDim' },
      }
    end
    local icon, word, hl = M.status(p)
    -- The icon says it, but for these: the spinner turns for all pep does, and a deleted
    -- plugin's row is otherwise as it was.
    local busy = p.activity ~= nil or p.state == 'loading' and not installed[p.name]
    local said = (busy or word == 'deleted') and word .. ' ' or ''
    local said_hl, name = hl, name_hl(p)
    -- In: that is all there is to say of it until the rest of its batch are too.
    if installed[p.name] then
      icon, hl, said, said_hl, name = '·', 'PepReady', 'installed ', 'PepLoaded', 'PepName'
    end
    local open = ctx.open[p.name] == true
    ---@type pep.Row
    local row = {
      plugin = p,
      head = true,
      n = i,
      id = p.name,
      fold = p.name,
      open = open,
      follow = p == follow and batch.number() or nil,
      { ' ' },
      { ctx.selected[p.name] and '✓ ' or '  ', 'PepMark' },
      { icon .. ' ', hl },
      { said, said_hl },
      { p.name, name },
      { ' ' },
    }
    if width >= 60 then
      vim.list_extend(row, commit(p, updates))
      row[#row + 1] = { ' ' }
    end

    local took = {}
    if busy then
      -- Its bar stays in a narrow window too.
      local far, n = M.far(p), math.max(bar_cells, 8)
      took = { { ' → ', 'PepText' }, { far and ('%d%% '):format(far) or '', 'PepBusy' } }
      vim.list_extend(took, far and cells.bar(far / 100, n, 'PepBusy') or cells.sweep(n, 'PepBusy'))
    elseif installed[p.name] then
      took = {}
    elseif p.state == 'loaded' and p.load_ms then
      local color = M.speed(p.load_ms)
      took = { { ' → ', 'PepText' }, { M.ms(p.load_ms), color } }
      if bar_cells > 0 then
        took[#took + 1] = { ' ' }
        vim.list_extend(took, cells.bar(slowest > 0 and p.load_ms / slowest or 0, bar_cells, color))
      end
    end

    local why = p.activity and doing(p, updates) or loads(p, needed_by, installed[p.name])
    vim.list_extend(row, cells.clip(why, width - cells.width(row) - cells.width(took) - 1))
    vim.list_extend(row, took)
    rows[#rows + 1] = row
    if open then
      vim.list_extend(rows, details(p, ctx))
    end
  end
  return rows
end

--- Whether something on it moves by itself: a spinner, a percent.
---@return boolean
function M.moving()
  for _, p in ipairs(require('pep').plugins()) do
    if p.activity or p.state == 'loading' then
      return true
    end
  end
  return batch.turning()
end

return M
