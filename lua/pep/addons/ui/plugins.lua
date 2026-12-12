-- The Plugins view: a row for each plugin, in load order.
--   ● loaded    hlchunk.nvim   fe5b1c2    ↯ event BufReadPost BufNewFile    7.7ms ━━━━───
-- its status, name, commit, what loads it (what did is underlined), and how long that took
-- beside the slowest. While pep works on it the last two say how far that is.

local cells = require('pep.addons.ui.cells')
local disk = require('pep.disk')
local handler = require('pep.handler')

local fit = cells.fit

local M = { name = 'Plugins' }

-- What loads a plugin, in the order that happens.
---@type { [1]: string, [2]: string, [3]: string }[] kind, icon, highlight
local kinds = {
  { 'now', '»', 'PepNow' },
  { 'later', '◷', 'PepLater' },
  { 'cmd', '❯', 'PepCmd' },
  { 'keys', '⌨', 'PepKeys' },
  { 'event', '↯', 'PepEvent' },
  { 'ft', '◆', 'PepFt' },
}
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
local function triggers(p)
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
  for kind in pairs(triggers(p)) do
    first = math.min(first, place[kind] or other)
  end
  return first
end

--- Plugins in the order they load: now, later, then by trigger. A dependency loads right
--- before the first that needs it, whatever its own spec says. Where each one is does not
--- change as it loads, so rows stay put.
---@param list pep.Plugin[]
---@return pep.Plugin[]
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
    if at[a.name] ~= at[b.name] then
      return at[a.name] < at[b.name]
    end
    local ra, rb = a.rank or math.huge, b.rank or math.huge
    if ra ~= rb then
      return ra < rb
    end
    return index[a.name] < index[b.name]
  end)
  return res
end

-- Columns -----------------------------------------------------------------------

---@param p pep.Plugin
---@return string icon, string word, string hl
local function status(p)
  if p.activity then
    return cells.spinner(), p.activity, 'PepBusy'
  elseif p.state == 'failed' then
    return '✗', 'failed', 'PepFailed'
  elseif p.state == 'disabled' then
    if p.reason == 'enabled' then
      return '⊘', 'disabled', 'PepOff'
    end
    return '◌', p.reason == 'cond' and 'cond off' or 'not needed', 'PepCond'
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
---@return { [1]: string, [2]: string? }[]
local function loads(p, needed_by)
  if p.state == 'failed' then
    -- Without the file it came from: the log has that.
    local line = (p.err or 'it did not say why'):match('[^\n]*'):gsub('%S+:%d+: ', '')
    return { { line, 'PepFailed' } }
  elseif p.state == 'disabled' then
    if p.reason == 'cond' then
      return { { 'cond is false', 'PepCond' }, { ' · installed, l loads it', 'PepDim' } }
    elseif p.reason == 'unneeded' then
      return { { 'only plugins that are off need it', 'PepDim' } }
    end
    return { { 'enabled = false', 'PepOff' } }
  end

  local parts = {}
  local did = p.state == 'loaded' and p.reason or nil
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
    local all = triggers(p)
    local shown = vim.list_slice(kinds)
    for kind in vim.spairs(all) do
      if not place[kind] then
        shown[#shown + 1] = { kind, '◇', 'PepEvent' }
      end
    end
    for _, k in ipairs(shown) do
      local values = all[k[1]]
      if values then
        parts[#parts + 1] = { (#parts > 0 and '  ' or '') .. k[2] .. ' ' .. k[1], k[3] }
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

  if #parts == 0 and not did then
    local names = needed_by[p.name]
    parts[1] = { '↳ ', 'PepDep' }
    parts[2] = { names and ('with ' .. table.concat(names, ', ')) or 'when asked', 'PepText' }
  elseif did and not fired then
    -- Something else came first: a plugin that needs it, a require(), you.
    local by = did == 'command' and ':Pep load' or did
    parts[#parts + 1] = { (#parts > 0 and '  ' or '') .. '↳ ', 'PepDep' }
    parts[#parts + 1] = { by, 'PepFired' }
  end
  return parts
end

---@param ms number
---@return string
local function speed(ms)
  return ms < 10 and 'PepFast' or ms < 30 and 'PepMedium' or 'PepSlow'
end

---@param n number
---@return string
function M.ms(n)
  return n >= 1000 and ('%.2fs'):format(n / 1000) or ('%.1fms'):format(n)
end

-- The view ----------------------------------------------------------------------

--- How many are in each state, and what pep is doing as a whole.
---@param list pep.Plugin[]
---@param updates table<string, pep.Update>
---@return pep.Row
local function summary(list, updates)
  local n = {} ---@type table<string, integer>
  for _, p in ipairs(list) do
    local key = p.state == 'registered' and 'pending' or p.state
    n[key] = (n[key] or 0) + 1
  end
  local row = { { '   ' } } ---@type pep.Row
  local function add(count, icon, word, hl)
    if count and count > 0 then
      row[#row + 1] = { icon .. ' ', hl }
      row[#row + 1] = { tostring(count), hl }
      row[#row + 1] = { (' %s   '):format(word), 'PepText' }
    end
  end
  add(n.loaded, '●', 'loaded', 'PepLoaded')
  add(n.loading, '◐', 'loading', 'PepBusy')
  add(n.pending, '○', 'waiting', 'PepNameWaiting')
  add(n.failed, '✗', 'failed', 'PepFailed')
  add(n.disabled, '⊘', 'off', 'PepCond')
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
---@param width integer the window's
---@param selected table<string, true>
---@return pep.Row[]
function M.rows(width, selected)
  local pep = require('pep')
  local list = M.sorted(pep.plugins())
  local updates = pep.updates and pep.updates() or {}
  local rows = { summary(list, updates) }
  if #list == 0 then
    rows[2] = { { '   No plugins yet: your specs list none.', 'PepDim' } }
    return rows
  end

  local slowest, longest, needed_by = 0, 12, {}
  for _, p in ipairs(list) do
    slowest = math.max(slowest, p.load_ms or 0)
    longest = math.max(longest, vim.api.nvim_strwidth(p.name))
    for _, name in ipairs(p.state ~= 'disabled' and p.deps or {}) do
      needed_by[name] = needed_by[name] or {}
      table.insert(needed_by[name], p.name)
    end
  end

  -- What loads a plugin takes what the other columns leave. In a narrow window the bar
  -- goes first, then the commit.
  local middle, most = {}, 0
  for i, p in ipairs(list) do
    middle[i] = p.activity and doing(p, updates) or loads(p, needed_by)
    most = math.max(most, cells.width(middle[i]))
  end
  local name_cells = math.min(longest, 28)
  local commit_cells = width >= 72 and (next(updates) and 12 or 8) or 0
  local bar_cells = width >= 92 and 16 or 0
  -- On a wide screen the rows stop growing, so your eye can follow one across.
  local left = math.min(width, math.max(140, most + 60))
    - (3 + 13 + name_cells + 2 + commit_cells + 1 + 9 + 1 + bar_cells + 1)
  local middle_cells = math.max(left, 0)

  for i, p in ipairs(list) do
    local icon, word, hl = status(p)
    local row = {
      plugin = p,
      { ' ' },
      { selected[p.name] and '✓ ' or '  ', 'PepMark' },
      { icon .. ' ', hl },
      { fit(word, 11), hl },
    }
    vim.list_extend(row, cells.fit_all({ { p.name, name_hl(p) } }, name_cells))
    row[#row + 1] = { '  ' }
    if commit_cells > 0 then
      vim.list_extend(row, cells.fit_all(commit(p, updates), commit_cells))
    end
    row[#row + 1] = { ' ' }
    vim.list_extend(row, cells.fit_all(middle[i], middle_cells))

    local text, share, color = '', nil, 'PepBusy'
    if p.activity then
      text, share = p.percent and ('%d%%'):format(p.percent) or '', (p.percent or 0) / 100
    elseif p.state == 'loaded' and p.load_ms then
      text, color = M.ms(p.load_ms), speed(p.load_ms)
      share = slowest > 0 and p.load_ms / slowest or 0
    elseif p.state == 'pending' or p.state == 'registered' then
      share = 0
    end
    row[#row + 1] = { fit(text, 9, true), color }
    row[#row + 1] = { ' ' }
    if bar_cells > 0 and share then
      vim.list_extend(row, cells.bar(share, bar_cells, color))
    end
    rows[#rows + 1] = row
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
  return false
end

return M
