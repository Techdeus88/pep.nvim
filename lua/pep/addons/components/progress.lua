-- How far that is: `███▏        31%`. Empty while nothing says.

local eighths = { '▏', '▎', '▍', '▌', '▋', '▊', '▉' }

--- `width` cells, filled to `percent` by the eighth of a cell.
---@param percent integer
---@param width integer
---@return string
local function meter(percent, width)
  local full, part = math.modf(percent / 100 * width)
  local last = eighths[math.floor(part * 8)] or ''
  return ('█'):rep(full) .. last .. (' '):rep(width - full - (last ~= '' and 1 or 0))
end

---@param p? pep.Progress
---@param opts pep.ComponentOpts
---@return string
return function(p, opts)
  if not (p and p.percent) then
    return ''
  end
  local width = opts.width or 10
  return ('%s%3d%%%%'):format(width > 0 and meter(p.percent, width) .. ' ' or '', p.percent)
end
