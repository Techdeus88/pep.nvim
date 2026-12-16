-- pep's log: every report, on a line with the time to the millisecond, the ms since pep
-- loaded, the level, and the plugin it is about, or `pep`. Each session that logs anything
-- has a file of its own in the log folder's pep/, named by when it started, so the names
-- sort by time: pep-2026-12-11-130842.log. The newest M.keep are kept; making a new one
-- deletes the oldest beyond that. Lines collect while a writer task appends them, so a burst of
-- reports opens the file once, off the main loop's back.
--
-- With debug on, every step pep takes goes there too, from setup() until the last plugin
-- loads: debug lines name the part of pep they come from. Turn it on with
-- setup({ debug = true }), or, to see the steps before setup() reads its options, with
-- vim.g.pep_debug = true or $PEP_DEBUG=1. The newest M.history of them are kept in memory as
-- well, for the drawer's Logs view: M.debug_lines(). Each burst of them is told of with the
-- Debug event, which nothing else sends and nothing logs.

local async = require('pep.async')

local uv = vim.uv

local M = {}

M.dir = vim.fs.joinpath(vim.fn.stdpath('log') --[[@as string]], 'pep')

--- How many session files are kept, this session's among them.
M.keep = 20

-- pep-<yyyy-mm-dd-hhmmss>, from when pep loaded: sorts by time, and has no `:`, which
-- Windows does not allow in a file name.
local stem = vim.fs.joinpath(M.dir, 'pep-' .. os.date('%Y-%m-%d-%H%M%S'))

--- This session's file. It is there once something is logged.
M.path = stem .. '.log'

local claimed = false

--- Delete the oldest session files beyond M.keep, by when each was last written, so the
--- files named the old way (pep11-12-26-13:08.log) go too. Never this session's.
local function prune()
  local files = {}
  for name, kind in vim.fs.dir(M.dir) do
    local path = vim.fs.joinpath(M.dir, name)
    local st = kind == 'file' and name:match('^pep.*%.log$') and path ~= M.path and uv.fs_stat(path)
    if st then
      files[#files + 1] = { path = path, mtime = st.mtime.sec + st.mtime.nsec / 1e9 }
    end
  end
  table.sort(files, function(a, b)
    return a.mtime > b.mtime
  end)
  for i = math.max(M.keep, 1), #files do
    os.remove(files[i].path)
  end
end

--- Make this session's file, before its first line. Another session that started in the
--- same second may have the name: then this one is `-2`, `-3` and so on.
local function claim()
  if claimed then
    return
  end
  claimed = true
  vim.fn.mkdir(M.dir, 'p')
  for n = 1, 99 do
    local path = n == 1 and M.path or ('%s-%d.log'):format(stem, n)
    local fd, _, code = uv.fs_open(path, 'wx', 420)
    if fd then
      uv.fs_close(fd)
      M.path = path
      pcall(prune)
      return
    elseif code ~= 'EEXIST' then
      return
    end
  end
end

--- Whether debug lines are written.
---@type boolean
M.debug_on = vim.g.pep_debug == true or (vim.env.PEP_DEBUG or '') ~= '' and vim.env.PEP_DEBUG ~= '0'

-- When pep loaded: each line says how long after that it came.
local t0 = uv.hrtime()

--- The ms since pep loaded: the clock of each line, in the file and in memory, and of
--- each message, so the two can be put in the order they happened.
---@return number
function M.ms()
  return (uv.hrtime() - t0) / 1e6
end

--- How many debug lines are kept in memory, the newest.
M.history = 5000

---@class pep.DebugLine
---@field time integer os.time()
---@field ms number M.ms()
---@field scope string
---@field msg string

-- The debug lines kept, in a ring: once it is full, the newest takes the place of the
-- oldest, at `first`, and nothing shifts.
---@type pep.DebugLine[]
local ring = {}
local first = 1

---@param line pep.DebugLine
local function remember(line)
  if M.history < 1 then
    return
  elseif #ring < M.history then
    ring[#ring + 1] = line
  else
    ring[first] = line
    first = first % #ring + 1
  end
end

--- The debug lines kept, oldest first.
---@return pep.DebugLine[]
function M.debug_lines()
  local res = {}
  for i = 0, #ring - 1 do
    res[#res + 1] = ring[(first - 1 + i) % #ring + 1]
  end
  return res
end

--- How many debug lines are kept.
---@return integer
function M.debug_count()
  return #ring
end

-- One Debug event a burst, once back on the main loop, and only while something listens.
local signalled = false
local function signal()
  local events = package.loaded['pep.events']
  if signalled or not (events and events.has('Debug')) then
    return
  end
  signalled = true
  vim.schedule(function()
    signalled = false
    events.emit('Debug')
  end)
end

---@type string[]
local pending = {}
---@type vim.async.Task?
local writer
-- Starting the writer logs its own task: that line must not start another writer.
local starting = false

---@async
local function flush()
  -- One tick, so the lines of one burst go together.
  async.tick()
  while #pending > 0 do
    local lines = pending
    pending = {}
    async.append(M.path, table.concat(lines, '\n') .. '\n')
  end
end

local function start_writer()
  if starting or (writer and not writer:completed()) or #pending == 0 then
    return
  end
  claim()
  starting = true
  local ok, t = pcall(async.spawn, 'pep log', flush)
  starting = false
  writer = ok and t or nil
end

---@param line string
local function push(line)
  pending[#pending + 1] = line
  if writer and not writer:completed() then
    return
  end
  -- A libuv callback may log: the writer starts once back on the main loop.
  if vim.in_fast_event() then
    vim.schedule(start_writer)
  else
    start_writer()
  end
end

-- What the writer has not written yet goes to the file at once on the way out.
vim.api.nvim_create_autocmd('VimLeave', {
  group = vim.api.nvim_create_augroup('pep.log', {}),
  callback = function()
    if #pending == 0 then
      return
    end
    claim()
    local f = io.open(M.path, 'a')
    if f then
      f:write(table.concat(pending, '\n'), '\n')
      f:close()
    end
    pending = {}
  end,
})

--- Append a line: the time to the millisecond, the ms since pep loaded, the level, and
--- what it is about. The same columns for every level, so a report lines up with the
--- debug lines around it.
---@param level string such as 'INFO'
---@param scope string the part of pep, such as 'loader', or the plugin
---@param msg string
---@param ms? number M.ms(), when the caller has it already
---@return integer s the time, os.time()
function M.log(level, scope, msg, ms)
  local s, us = uv.gettimeofday()
  push(
    ('%s.%03d +%9.1fms %-5s [%s] %s'):format(
      os.date('%H:%M:%S', s),
      math.floor((us or 0) / 1000),
      ms or M.ms(),
      level,
      scope,
      msg
    )
  )
  return s
end

---@param v any
---@return boolean
local function is_plugin(v)
  return type(v) == 'table' and type(v.name) == 'string' and v.data ~= nil
end

--- An argument as it reads in a debug line: a plugin by its name, a list of plugins as
--- their names and how many, another table inspected on one line, three levels deep.
---@param v any
---@return any
local function shown(v)
  if type(v) ~= 'table' then
    return v == nil and 'nil' or v
  end
  if is_plugin(v) then
    return v.name
  end
  if is_plugin(v[1]) then
    local names = {}
    for i, p in ipairs(v) do
      names[i] = is_plugin(p) and p.name or tostring(p)
    end
    return ('%d [%s]'):format(#names, table.concat(names, ', '))
  end
  if next(v) == nil then
    return '0 []'
  end
  return (vim.inspect(v, { newline = ' ', indent = '', depth = 3 }))
end

--- A debug line: `fmt` formatted with the arguments, which may be plugins or other
--- tables. Nothing at all while debug is off, so a call costs one check.
---@param scope string the part of pep, such as 'loader'
---@param fmt string
---@param ... any
function M.debug(scope, fmt, ...)
  if not M.debug_on then
    return
  end
  local n = select('#', ...)
  local args = { ... }
  for i = 1, n do
    args[i] = shown(args[i])
  end
  local ok, msg = pcall(string.format, fmt, unpack(args, 1, n))
  if not ok then
    msg = fmt .. ' ' .. table.concat(vim.tbl_map(tostring, args), ' ')
  end
  local ms = M.ms()
  remember({ time = M.log('DEBUG', scope, msg, ms), ms = ms, scope = scope, msg = msg })
  signal()
end

return M
