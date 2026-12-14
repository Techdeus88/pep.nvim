-- What the Profile view draws from: the parts of startup and of each load, as ui/init.lua
-- recorded them, put in bursts, and drawn as bars on a time axis.

local cells = require('pep.addons.ui.cells')

local M = {}

---@class pep.ui.Span something that ran, from an event that told of it
---@field kind 'phase'|'step'|'run'|'before' before: Neovim, until pep began
---@field name string the phase, the part of the load, or where your function is
---@field from integer hrtime
---@field to integer hrtime
---@field ok boolean
---@field plugin? pep.Plugin of a step
---@field when? 'now'|'later' what your function was given to
---@field opts? table of packadd: your spec's, before the plugin had them

---@class pep.ui.Burst what ran without a break: startup, or what one trigger loaded
---@field from integer hrtime, where its axis begins
---@field to integer hrtime
---@field startup boolean
---@field spans pep.ui.Span[] in the order they began

-- This long with nothing running, in ns, and what comes next is a burst of its own.
local gap = 500e6

--- Startup, then whatever ran after it, in the order it did. Each has an axis of its own: on
--- one for all, startup would be a dot beside the minutes until you opened a file.
---@param spans pep.ui.Span[]
---@param start integer hrtime startup counts from
---@param over integer hrtime startup ended at
---@return pep.ui.Burst[]
function M.bursts(spans, start, over)
  local sorted = vim.list_slice(spans)
  -- A phase before what ran in it.
  table.sort(sorted, function(a, b)
    if a.from ~= b.from then
      return a.from < b.from
    end
    return a.to > b.to
  end)
  local first = { from = start, to = over, startup = true, spans = {} } ---@type pep.ui.Burst
  local list, last = { first }, first
  for _, s in ipairs(sorted) do
    if s.from > over and (last == first or s.from > last.to + gap) then
      last = { from = s.from, to = s.to, startup = false, spans = {} }
      list[#list + 1] = last
    end
    last.to = math.max(last.to, s.to)
    table.insert(last.spans, s)
  end
  return list
end

--- The time these cover, in ms, counted once where they overlap: a config that loads another
--- plugin holds all of that one's load.
---@param spans pep.ui.Span[]
---@return number
function M.covered(spans)
  local sorted = vim.list_slice(spans)
  table.sort(sorted, function(a, b)
    return a.from < b.from
  end)
  local sum, reached = 0, 0
  for _, s in ipairs(sorted) do
    sum = sum + math.max(0, s.to - math.max(s.from, reached))
    reached = math.max(reached, s.to)
  end
  return sum / 1e6
end

--- What is left of `spans` without the time `others` took.
---@param spans pep.ui.Span[]
---@param others pep.ui.Span[]
---@return pep.ui.Span[]
function M.without(spans, others)
  local left = spans
  for _, o in ipairs(others) do
    local next_left = {}
    for _, s in ipairs(left) do
      if o.to <= s.from or o.from >= s.to then
        next_left[#next_left + 1] = s
      else
        if o.from > s.from then
          next_left[#next_left + 1] = vim.tbl_extend('force', s, { to = o.from })
        end
        if o.to < s.to then
          next_left[#next_left + 1] = vim.tbl_extend('force', s, { from = o.to })
        end
      end
    end
    left = next_left
  end
  return left
end

-- The axis ----------------------------------------------------------------------

---@class pep.ui.Axis
---@field from integer hrtime
---@field to integer hrtime
---@field cells integer
---@field ticks { [1]: integer, [2]: string }[] cell, counted from 0, and label

---@param burst pep.ui.Burst
---@param width integer cells
---@return pep.ui.Axis
function M.axis(burst, width)
  local span = math.max(burst.to - burst.from, 1000) / 1e6
  local axis = { from = burst.from, to = burst.from + math.ceil(span * 1e6), cells = width, ticks = {} }
  -- The first round step that leaves each label some 12 cells.
  local step = 10 ^ math.floor(math.log10(span * 12 / width))
  for _, by in ipairs({ 1, 2, 5, 10 }) do
    if step * by * width / span >= 12 then
      step = step * by
      break
    end
  end
  for i = 0, math.floor(span / step) do
    local at, n = math.floor(i * step / span * width), i * step
    local label = n == 0 and '0' or n >= 1000 and ('%gs'):format(n / 1000) or ('%gms'):format(n)
    if at + #label <= width then
      axis.ticks[#axis.ticks + 1] = { at, label }
    end
  end
  return axis
end

--- The labels of an axis, each at its tick.
---@param axis pep.ui.Axis
---@return { [1]: string, [2]: string? }[]
function M.labels(axis)
  local text = ''
  for _, t in ipairs(axis.ticks) do
    text = cells.fit(text, t[1]) .. t[2]
  end
  return { { text, 'PepDim' } }
end

--- Spans as a bar on an axis, each half of a cell in the color of what ran longest in it, and
--- a faint line at each tick. The shortest still shows.
---@param axis pep.ui.Axis
---@param spans pep.ui.Span[]
---@param color fun(s: pep.ui.Span): string
---@return { [1]: string, [2]: string? }[]
function M.bar(axis, spans, color)
  local halves, per = axis.cells * 2, (axis.to - axis.from) / (axis.cells * 2)
  local best = {} ---@type table<integer, { [1]: number, [2]: string }>
  for _, s in ipairs(spans) do
    local from, to = (s.from - axis.from) / per, (s.to - axis.from) / per
    for i = math.max(0, math.floor(from)), math.min(halves - 1, math.floor(to)) do
      local part = math.min(to, i + 1) - math.max(from, i)
      if not best[i] or part > best[i][1] then
        best[i] = { part, color(s) }
      end
    end
  end
  local grid = {} ---@type table<integer, true>
  for _, t in ipairs(axis.ticks) do
    grid[t[1]] = true
  end

  local out = {} ---@type { [1]: string, [2]: string? }[]
  local function add(text, hl)
    local last = out[#out]
    if last and last[2] == hl then
      last[1] = last[1] .. text
    else
      out[#out + 1] = { text, hl }
    end
  end
  for i = 0, axis.cells - 1 do
    local left, right = best[2 * i], best[2 * i + 1]
    if left and right then
      add('━', (left[1] >= right[1] and left or right)[2])
    elseif left or right then
      add(left and '╸' or '╺', (left or right)[2])
    elseif grid[i] then
      add('┊', 'PepTrack')
    else
      add(' ', 'PepTrack')
    end
  end
  return out
end

return M
