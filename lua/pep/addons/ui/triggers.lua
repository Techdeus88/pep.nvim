-- The Triggers view: everything that loads a plugin, and what is behind it.
--   ▾ ↯ Events 5  1 waiting to fire
--     ● BufReadPost ● ● ● fired at 98.2ms
-- A dot for each plugin: full once it is loaded. A trigger waits while one of its plugins
-- does, then says when it first fired, counted from when Neovim started; `never fired` is
-- one whose plugins all loaded some other way. Open, the plugins are listed by name.

local handler = require('pep.handler')
local plugins = require('pep.addons.ui.plugins')

local M = { name = 'Triggers', numbered = true }

-- The groups, as they are listed. A handler you added gets one of its own after them.
---@type { [1]: string, [2]: string }[] kind, title
local groups = {
  { 'event', 'Events' },
  { 'ft', 'Filetypes' },
  { 'cmd', 'Commands' },
  { 'keys', 'Keys' },
}

---@type table<string, { [1]: string, [2]: string }> kind -> icon, highlight
local looks = {}
for _, k in ipairs(plugins.kinds) do
  looks[k[1]] = { k[2], k[3] }
end
looks.schedule = { '»', 'PepNow' }

---@class pep.ui.Trigger
---@field id string
---@field label string
---@field modes string[] of a key, when they are not just normal mode
---@field plugins pep.Plugin[]
---@field fired? number ms after Neovim started
---@field waiting integer

---@param p pep.Plugin
---@return boolean
local function waits(p)
  return not p.deleted and (p.state == 'pending' or p.state == 'registered' or p.state == 'loading')
end

--- Every trigger of plugins that are on, by kind: those that wait first, then those that
--- fired, in that order, then those that never did.
---@return table<string, pep.ui.Trigger[]>
local function collect()
  local res, by_id = {}, {}
  local start = require('pep').start_time()
  for _, p in ipairs(plugins.sorted(require('pep').plugins())) do
    for kind, values in pairs(p.state ~= 'disabled' and plugins.triggers(p) or {}) do
      for _, v in ipairs(values) do
        local key = type(v) == 'table' and v.lhs or tostring(v)
        local id = kind .. ' ' .. key
        local t = by_id[id]
        if not t then
          -- A filetype waits as the event `FileType lua`.
          local at = handler.fired[(kind == 'ft' and 'event' or kind) .. ' ' .. key]
          local label = kind == 'cmd' and ':' .. key or kind == 'ft' and key:gsub('^FileType ', '') or key
          t = { id = id, label = label, modes = {}, plugins = {}, waiting = 0 }
          t.fired = at and (at - start) / 1e6
          by_id[id], res[kind] = t, res[kind] or {}
          table.insert(res[kind], t)
        end
        for _, mode in ipairs(type(v) == 'table' and v.modes or {}) do
          if not vim.list_contains(t.modes, mode) then
            t.modes[#t.modes + 1] = mode
          end
        end
        if not vim.list_contains(t.plugins, p) then
          t.plugins[#t.plugins + 1] = p
          t.waiting = t.waiting + (waits(p) and 1 or 0)
        end
      end
    end
  end
  ---@param t pep.ui.Trigger
  local function rank(t)
    return t.waiting > 0 and 1 or t.fired and 2 or 3
  end
  for _, list in pairs(res) do
    ---@param a pep.ui.Trigger
    ---@param b pep.ui.Trigger
    table.sort(list, function(a, b)
      if rank(a) ~= rank(b) then
        return rank(a) < rank(b)
      elseif rank(a) == 2 and a.fired ~= b.fired then
        return a.fired < b.fired
      end
      return a.label < b.label
    end)
  end
  return res
end

--- A dot for each plugin.
---@param row pep.Row
---@param list pep.Plugin[]
local function dots(row, list)
  for _, p in ipairs(list) do
    local icon, _, hl = plugins.status(p)
    row[#row + 1] = { ' ' .. icon, hl == 'PepWaiting' and 'PepReady' or hl }
  end
  row[#row + 1] = { ' ' }
end

---@param n integer
---@param word string
---@return string
local function count(n, word)
  return ('%d %s'):format(n, word)
end

--- The plugins behind a row, by name, and what loaded each.
---@param rows pep.Row[]
---@param id string the row's
---@param list pep.Plugin[]
local function behind(rows, id, list)
  for i, p in ipairs(list) do
    local icon, word, hl = plugins.status(p)
    ---@type pep.Row
    local row = {
      id = id .. '/' .. p.name,
      n = i,
      fold = id,
      open = true,
      { '     │ ', 'PepTrack' },
      { icon .. ' ' .. word .. ' ', hl },
      { p.name, p.state == 'loaded' and 'PepName' or 'PepNameWaiting' },
    }
    if p.state == 'loaded' and p.reason then
      row[#row + 1] = { ' by ' .. (p.reason == 'command' and ':Pep load' or p.reason), 'PepDim' }
    end
    rows[#rows + 1] = row
  end
end

---@return integer
function M.count()
  local n = 0
  for _, list in pairs(collect()) do
    n = n + #list
  end
  return n
end

---@param ctx pep.Ctx
---@return pep.Row[]
function M.rows(ctx)
  local rows = {} ---@type pep.Row[]

  --- A group's own row. It is open until you close it.
  ---@param kind string
  ---@param title string
  ---@param n integer
  ---@param waiting integer how many of them wait
  ---@return boolean open
  local function group(kind, title, n, waiting)
    if #rows > 0 then
      rows[#rows + 1] = { { '' } }
    end
    local id = 'group ' .. kind
    local open = ctx.open[id] ~= false
    local look = looks[kind] or { '◇', 'PepEvent' }
    rows[#rows + 1] = {
      id = id,
      fold = id,
      open = open,
      { open and ' ▾ ' or ' ▸ ', 'PepSection' },
      { look[1] .. ' ', look[2] },
      { title .. ' ', 'PepSection' },
      { tostring(n), 'PepDim' },
      { waiting > 0 and '  ' .. count(waiting, 'waiting to fire') or '', 'PepReady' },
    }
    return open
  end

  local all = collect()
  local shown = vim.list_slice(groups)
  for kind in vim.spairs(all) do
    if not looks[kind] then
      shown[#shown + 1] = { kind, kind:sub(1, 1):upper() .. kind:sub(2) }
    end
  end
  for _, g in ipairs(shown) do
    local list = all[g[1]] or {}
    local waiting = #vim.tbl_filter(function(t) ---@param t pep.ui.Trigger
      return t.waiting > 0
    end, list)
    if #list > 0 and group(g[1], g[2], #list, waiting) then
      for i, t in ipairs(list) do
        local open = ctx.open[t.id] == true
        local icon, hl, name_hl, text = '◌', 'PepDim', 'PepDim', 'never fired'
        if t.waiting > 0 then
          icon, hl, name_hl, text = '○', 'PepReady', 'PepName', count(t.waiting, 'waiting')
        elseif t.fired then
          icon, hl, name_hl, text = '●', 'PepLoaded', 'PepName', 'fired at ' .. plugins.ms(t.fired)
        end
        local row = { id = t.id, n = i, fold = t.id, open = open, { '   ' }, { icon .. ' ', hl }, { t.label, name_hl } }
        if #t.modes > 0 and not (#t.modes == 1 and t.modes[1] == 'n') then
          row[#row + 1] = { ' ' .. table.concat(t.modes, ' '), 'PepDim' }
        end
        dots(row, t.plugins)
        row[#row + 1] = { text, hl }
        rows[#rows + 1] = row
        if open then
          behind(rows, t.id, t.plugins)
        end
      end
    end
  end

  -- What needs no trigger: startup, the queue after it, and what loads with another.
  local slots = {
    { 'now', '»', 'PepNow', {} },
    { 'later', '◷', 'PepLater', {} },
    { 'dependencies', '↳', 'PepDep', {} },
    { 'when asked', '·', 'PepDim', {} },
  }
  local list, needed = plugins.sorted(require('pep').plugins()), {}
  for _, p in ipairs(list) do
    for _, name in ipairs(p.state ~= 'disabled' and p.deps or {}) do
      needed[name] = true
    end
  end
  for _, p in ipairs(list) do
    local slot ---@type integer?
    if p.state == 'disabled' then
      slot = nil
    elseif p.when ~= 'trigger' then
      slot = p.when == 'now' and 1 or 2
    elseif not next(plugins.triggers(p)) then
      slot = needed[p.name] and 3 or 4
    end
    if slot then
      table.insert(slots[slot][4], p)
    end
  end
  slots = vim.tbl_filter(function(s)
    return #s[4] > 0
  end, slots)
  if #slots > 0 and group('schedule', 'Schedule', #slots, 0) then
    for i, s in ipairs(slots) do
      local id = 'schedule ' .. s[1]
      local open = ctx.open[id] == true
      local row = { id = id, n = i, fold = id, open = open, { '   ' }, { s[2] .. ' ', s[3] }, { s[1], 'PepName' } }
      dots(row, s[4])
      local failed, waiting, loaded = 0, 0, 0
      for _, p in ipairs(s[4]) do
        failed = failed + (p.state == 'failed' and 1 or 0)
        waiting = waiting + (waits(p) and 1 or 0)
        loaded = loaded + (p.state == 'loaded' and 1 or 0)
      end
      if failed > 0 then
        row[#row + 1] = { count(failed, 'failed '), 'PepFailed' }
      end
      if waiting > 0 then
        row[#row + 1] = { count(waiting, 'waiting'), 'PepReady' }
      elseif loaded == #s[4] then
        row[#row + 1] = { 'all loaded', 'PepLoaded' }
      end
      rows[#rows + 1] = row
      if open then
        behind(rows, id, s[4])
      end
    end
  end

  if #rows == 0 then
    rows[1] = { { '   No plugins yet: your specs list none.', 'PepDim' } }
  end
  return rows
end

M.moving = plugins.moving

return M
