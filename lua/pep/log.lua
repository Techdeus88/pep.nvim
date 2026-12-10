-- pep's log file: every report, with the time. Lines collect while a writer task appends
-- them, so a burst of reports opens the file once, off the main loop's back.

local async = require('pep.async')

local M = {}

M.path = vim.fs.joinpath(vim.fn.stdpath('log') --[[@as string]], 'pep.log')

---@type string[]
local pending = {}
---@type vim.async.Task?
local writer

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

--- Append a line made of the arguments, tables inspected.
---@return string line
function M.log(...)
  local parts = {}
  for i = 1, select('#', ...) do
    local v = select(i, ...)
    parts[#parts + 1] = type(v) == 'string' and v or vim.inspect(v)
  end
  local line = os.date('%H:%M:%S ') .. table.concat(parts, ' ')
  pending[#pending + 1] = line
  if not (writer and not writer:completed()) then
    writer = async.spawn('pep log', flush)
  end
  return line
end

return M
