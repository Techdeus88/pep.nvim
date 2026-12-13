-- The rules the code keeps, read from the source: vim.async is touched in async.lua only,
-- and the one blocking wait, Task:wait(), has one caller, pep.load(). Add-ons keep to them
-- too, and pep knows none of them by name.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')

local dir = vim.fs.joinpath(H.root, 'lua', 'pep')

--- Each line of pep's source matching `pattern`, as 'file:line', comments left out, and
--- strings unless `strings`.
---@param pattern string
---@param strings? boolean
---@return string[]
local function find(pattern, strings)
  local hits = {}
  for name in vim.fs.dir(dir, { depth = 5 }) do
    local n = 0
    for line in name:find('%.lua$') and io.lines(vim.fs.joinpath(dir, name)) or function() end do
      n = n + 1
      local code = strings and line or line:gsub("'[^']*'", "''"):gsub('"[^"]*"', '""')
      code = code:gsub('%-%-.*$', '')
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

  -- In pep, only addon.lua says where add-ons are; no add-on names another.
  local homes = vim.tbl_map(
    function(hit)
      return hit:match('^[^:]+')
    end,
    vim.tbl_filter(function(hit)
      -- One in several files names its own.
      return not vim.startswith(hit, 'addons/ui/') and not vim.startswith(hit, 'addons/components/')
    end, find('pep%.addons', true))
  )
  H.eq(homes, { 'addon.lua' }, 'nothing else names an add-on')
  for _, own in ipairs({ 'ui', 'components' }) do
    local function inside(hit)
      return vim.startswith(hit, ('addons/%s/'):format(own))
    end
    H.eq(
      vim.tbl_filter(inside, find('pep%.addons', true)),
      find('pep%.addons%.' .. own, true),
      own .. ' names only itself, and nothing else names it'
    )
  end
end)
