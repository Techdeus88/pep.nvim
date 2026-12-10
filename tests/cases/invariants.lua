-- The rules the code keeps, read from the source: vim.async is touched in async.lua only,
-- and the one blocking wait, Task:wait(), has one caller, pep.load().
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')

local dir = vim.fs.joinpath(H.root, 'lua', 'pep')

--- Each line of pep's source matching `pattern`, as 'file:line', comments and strings left out.
---@param pattern string
---@return string[]
local function find(pattern)
  local hits = {}
  for name in vim.fs.dir(dir) do
    local n = 0
    for line in io.lines(vim.fs.joinpath(dir, name)) do
      n = n + 1
      local code = line:gsub("'[^']*'", "''"):gsub('"[^"]*"', '""'):gsub('%-%-.*$', '')
      if code:find(pattern) then
        hits[#hits + 1] = ('%s:%d'):format(name, n)
      end
    end
  end
  table.sort(hits)
  return hits
end

H.after_startup(function()
  local uses = vim.tbl_filter(function(hit)
    return not hit:find('^async%.lua:')
  end, find('vim%.async'))
  H.eq(uses, {}, 'vim.async only in async.lua')

  local blocks = find('async%.block%(')
  H.eq(#blocks, 1, 'one call of block()')
  H.eq(blocks[1]:match('^[^:]+'), 'init.lua', 'from pep.load()')

  local waits = find(':p?wait%(')
  H.eq(#waits, 1, 'one Task:wait() in all of pep')
  H.eq(waits[1]:match('^[^:]+'), 'async.lua', 'inside block()')
end)
