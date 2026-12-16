-- The Logs view: everything pep and vim.pack say, and each step pep takes, as it happens,
-- newest last. From the messages add-on, and with debug on, pep's debug lines among them, in
-- the order they happened; with the add-on off, from this session's log file.

local cells = require('pep.addons.ui.cells')

-- `tail`: it opens at its end, and stays there as it grows.
local M = { name = 'Logs', tail = true, numbered = true }

local levels = vim.log.levels
local level_hl = { [levels.ERROR] = 'PepFailed', [levels.WARN] = 'PepUpdate', [levels.INFO] = 'PepLater' }
local level_of = { ERROR = levels.ERROR, WARN = levels.WARN, INFO = levels.INFO, DEBUG = levels.DEBUG }
local level_icon = { [levels.ERROR] = '✗', [levels.WARN] = '▲', [levels.INFO] = '●' }

-- What a step is about, by the event that told of it.
local tags = {
  Load = { 'load', 'PepLoaded' },
  PackPre = { 'disk', 'PepCmd' },
  Pack = { 'disk', 'PepCmd' },
  Build = { 'build', 'PepEvent' },
  Done = { 'startup', 'PepLater' },
  Later = { 'startup', 'PepLater' },
  pep = { 'pep', 'PepNow' },
  ['vim.pack'] = { 'vim.pack', 'PepKeys' },
  git = { 'git', 'PepFt' },
}

---@class pep.ui.Line
---@field time string
---@field level integer
---@field source string
---@field plugin? string
---@field msg string
---@field debug? boolean a debug line

--- This session's log file, read: what there is without the messages add-on.
---@return pep.ui.Line[]
local function from_file()
  local path = require('pep.log').path
  local res = {}
  for _, line in ipairs(vim.uv.fs_stat(path) and vim.fn.readfile(path, '', -1000) or {}) do
    local time, level, scope, msg = line:match('^(%S+)%.%d+ %+%s*[%d.]+ms (%u+)%s+%[(.-)%] (.*)$')
    if time then
      local plugin = require('pep').plugin(scope) and scope or nil
      res[#res + 1] = {
        time = time,
        level = level_of[level] or levels.INFO,
        source = plugin and 'pep' or scope,
        plugin = plugin,
        msg = msg,
      }
    elseif #res > 0 then
      res[#res].msg = res[#res].msg .. '\n' .. line
    end
  end
  return res
end

---@param m pep.Message
---@return pep.ui.Line
local function from_message(m)
  return { time = os.date('%H:%M:%S', m.time), level = m.level, source = m.source, plugin = m.plugin, msg = m.msg }
end

---@param d pep.DebugLine
---@return pep.ui.Line
local function from_debug(d)
  return { time = os.date('%H:%M:%S', d.time), level = levels.DEBUG, source = d.scope, msg = d.msg, debug = true }
end

---@return pep.ui.Line[]
local function lines()
  local pep = require('pep')
  if not pep.messages then
    return from_file()
  end
  local messages = pep.messages()
  local log = require('pep.log')
  if not log.debug_on then
    return vim.tbl_map(from_message, messages)
  end
  -- Both are oldest first: take whichever came first. A debug line goes before a message of
  -- the same ms, as the event's line goes before what its subscribers made of it.
  local debug = log.debug_lines()
  local res = {}
  local i, j = 1, 1
  while i <= #messages or j <= #debug do
    local m, d = messages[i], debug[j]
    if d and (not m or d.ms <= (m.ms or math.huge)) then
      res[#res + 1] = from_debug(d)
      j = j + 1
    else
      res[#res + 1] = from_message(m)
      i = i + 1
    end
  end
  return res
end

---@return integer
function M.count()
  local pep = require('pep')
  if not pep.messages then
    return 0
  end
  local log = require('pep.log')
  return #pep.messages() + (log.debug_on and log.debug_count() or 0)
end

---@return pep.Row[]
function M.rows()
  local rows = {}
  for n, m in ipairs(lines()) do
    local tag = m.debug and { m.source, 'PepDim' } or tags[m.source] or { m.source, 'PepText' }
    local hl = m.debug and 'PepDim'
      or m.level >= levels.WARN and level_hl[m.level]
      or m.level == levels.INFO and 'PepNameWaiting'
      or 'PepText'
    for i, text in ipairs(vim.split(m.msg, '\n')) do
      local row ---@type pep.Row
      if i == 1 then
        row = {
          n = n,
          { ' ' },
          { m.time .. '  ', 'PepDim' },
          { (level_icon[m.level] or '·') .. ' ', level_hl[m.level] or 'PepTrack' },
          { cells.fit(tag[1], 10), tag[2] },
        }
      else
        row = { { (' '):rep(23) } }
      end
      -- The plugin it is about stands out.
      local from, to
      if i == 1 and m.plugin then
        from, to = text:find(m.plugin, 1, true)
      end
      if from then
        row[#row + 1] = { text:sub(1, from - 1), hl }
        row[#row + 1] = { text:sub(from, to), 'PepName' }
        row[#row + 1] = { text:sub(to + 1), hl }
      else
        row[#row + 1] = { text, hl }
      end
      rows[#rows + 1] = row
    end
  end
  if #rows == 0 then
    rows[1] = { { '   Nothing yet.', 'PepDim' } }
  end
  return rows
end

---@return boolean
function M.moving()
  return false
end

return M
