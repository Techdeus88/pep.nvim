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
-- vim.g.pep_debug = true or $PEP_DEBUG=1.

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
function M.log(level, scope, msg)
  local s, us = uv.gettimeofday()
  push(
    ('%s.%03d +%9.1fms %-5s [%s] %s'):format(
      os.date('%H:%M:%S', s),
      math.floor((us or 0) / 1000),
      (uv.hrtime() - t0) / 1e6,
      level,
      scope,
      msg
    )
  )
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
  M.log('DEBUG', scope, msg)
end

return M
