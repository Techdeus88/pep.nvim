-- How many plugins have an update: `↑ 3`. From the last check, so empty before one, and
-- without the updates add-on.

---@param _ any
---@param opts pep.ComponentOpts
---@return string
return function(_, opts)
  local pep = require('pep')
  local n = pep.updates and vim.tbl_count(pep.updates()) or 0
  return n > 0 and ('%s %d'):format(opts.icon or '↑', n) or ''
end
