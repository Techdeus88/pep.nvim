-- How many plugins have an update: `↑ 3`. From the last check, so empty before one.

---@param _ any
---@param opts pep.ComponentOpts
---@return string
return function(_, opts)
  local pep = require('pep')
  local n = vim.tbl_count(pep.updates())
  return n > 0 and ('%s %d'):format(opts.icon or '↑', n) or ''
end
