-- The dependency graph, worked out when specs register and before any task starts:
-- the order plugins load in, and the cycles in your specs, each reported once with
-- its whole path.
--
-- A cycle does not fail its plugins. One edge of it is cut, the one that closes it when
-- the graph is walked in the order you declared, and the plugin on that edge loads
-- without waiting for the other. So a cycle never reaches the loader, which would
-- otherwise find it while a load waits (async.CYCLE). That check stays for the cycles
-- no spec shows: a config whose require() needs a plugin that depends on it.

local M = {}

-- Cycles already reported, by their path: add() reworks the whole graph.
---@type table<string, true>
local reported = {}

---@param path string[]
---@return string
local function show(path)
  return table.concat(
    vim.tbl_map(function(n)
      return '`' .. n .. '`'
    end, path),
    ' → '
  )
end

--- Order every plugin, dependencies first, and cut each cycle. Sets `p.rank` (the place
--- in that order) and `p.cut` (the dependencies `p` does not wait for), and returns the
--- cycles found, each a path that ends where it starts.
---@param list pep.Plugin[] in declaration order
---@param plugins table<string, pep.Plugin>
---@param first? pep.Plugin the one to come before all others, after what it needs
---@return string[][] cycles
function M.build(list, plugins, first)
  local mark = {} ---@type table<pep.Plugin, 'open'|'done'>
  local stack = {} ---@type pep.Plugin[]
  local rank = 0
  local cycles = {}

  ---@param p pep.Plugin
  local function visit(p)
    mark[p] = 'open'
    stack[#stack + 1] = p
    p.cut = nil
    for _, name in ipairs(p.deps or {}) do
      local d = plugins[name]
      if d and mark[d] == 'open' then
        -- Closes a cycle: from d, along the stack, back to d.
        p.cut = p.cut or {}
        p.cut[name] = true
        local path = {}
        for i = #stack, 1, -1 do
          table.insert(path, 1, stack[i].name)
          if stack[i] == d then
            break
          end
        end
        path[#path + 1] = d.name
        cycles[#cycles + 1] = path
      elseif d and not mark[d] then
        visit(d)
      end
    end
    stack[#stack] = nil
    mark[p] = 'done'
    rank = rank + 1
    p.rank = rank
  end

  if first then
    visit(first)
  end
  for _, p in ipairs(list) do
    if not mark[p] then
      visit(p)
    end
  end
  local log = require('pep.log')
  if log.debug_on then
    local order = vim.list_slice(list)
    M.sort(order)
    log.debug('graph', 'load order: %s', order)
    for _, path in ipairs(cycles) do
      log.debug('graph', 'cycle: %s', table.concat(path, ' -> '))
    end
  end
  return cycles
end

--- Rework the graph after specs register, and warn once about each new cycle.
---@param report fun(msg: string, level?: integer)
function M.check(report)
  local state = require('pep.state')
  for _, path in ipairs(M.build(state.list, state.plugins, require('pep.theme').plugin)) do
    local key = table.concat(path, '\0')
    if not reported[key] then
      reported[key] = true
      local msg = 'dependency cycle: %s; `%s` loads without waiting for `%s`'
      report(msg:format(show(path), path[#path - 1], path[#path]), vim.log.levels.WARN)
    end
  end
end

--- Plugins sorted the way they load: your colorscheme's first, dependencies before what
--- needs them, else in declaration order.
---@param plugins pep.Plugin[]
---@return pep.Plugin[]
function M.sort(plugins)
  table.sort(plugins, function(a, b)
    return (a.rank or math.huge) < (b.rank or math.huge)
  end)
  return plugins
end

return M
