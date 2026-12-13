-- What pep is doing: `installing 3/12`, or `building neogit` when it is one plugin. With a
-- spinner in front while nothing says how far that is, which is when `progress` is empty.

local frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

---@param p? pep.Progress
---@return string
return function(p)
  if not p then
    return ''
  end
  local what = p.total > 1 and ('%s %d/%d'):format(p.kind, p.done, p.total)
    or p.names[1] and ('%s %s'):format(p.kind, p.names[1])
    or p.kind
  what = what:gsub('%%', '%%%%')
  if p.percent then
    return what
  end
  return ('%s %s'):format(frames[math.floor(vim.uv.hrtime() / 1e8) % #frames + 1], what)
end
