-- One line on how a vim.pack call ended, the same way for each of them: what it reached,
-- what failed, how long it took. disk.lua and init.lua report these; anything listening to
-- PackOp, Installed, Updated or Deleted can build the same line from the payload.
--
--   add     installed 3 plugins: a, b, c · 1 plugin failed: d · in 2.1s
--           installed 3 plugins · in 2.1s, when each was reported as it installed
--   update  updated 2 plugins: a, b · in 0.8s · restart to use the new code of what was loaded
--   del     deleted 1 plugin: a · in 0.1s
--   build   built 2 plugins: a, b · 1 plugin failed: c · in 3.4s
--   get     12 plugins on disk · 10 added this session · 2 orphans: x, y · in 0.0s

local M = {}

---@alias pep.Op 'add'|'update'|'del'|'get'|'build'

--- Names, sorted and joined.
---@param names string[]
---@return string
function M.list(names)
  local sorted = vim.list_slice(names)
  table.sort(sorted)
  return table.concat(sorted, ', ')
end

--- `n` of something, plural when it is not one: 1 plugin, 2 plugins.
---@param n integer
---@param one string
---@return string
function M.count(n, one)
  return ('%d %s%s'):format(n, one, n == 1 and '' or 's')
end

---@param n integer
---@param one string
---@param names string[]
---@return string
local function counted(n, one, names)
  return ('%s: %s'):format(M.count(n, one), M.list(names))
end

-- The ops that change the disk: what they did, and what they say when they did nothing.
---@type table<string, { done: string, verb: string, none: string }>
local changes = {
  add = { done = 'installed', verb = 'installed', none = 'nothing installed' },
  update = { done = 'updated', verb = 'updated', none = 'nothing to update' },
  del = { done = 'deleted', verb = 'deleted', none = 'nothing deleted' },
  build = { done = 'built', verb = 'built', none = 'nothing built' },
}
-- The names an Updated or Deleted payload already uses for them.
changes.delete = changes.del

---@class pep.OpResult
---@field names? string[] what it was asked about
---@field installed? string[] add: what is on disk now that was not before
---@field updated? string[] update: what moved
---@field deleted? string[] del: what is gone
---@field built? string[] build: what built
---@field failed? string[] what it could not do
---@field each? boolean what it reached was reported one by one: say only how many
---@field ms number how long it took
---@field restart? boolean update: something loaded changed under you
---@field total? integer get: how many vim.pack has
---@field active? integer get: how many vim.pack.add() was given this session (vim.pack's `active`)
---@field orphans? string[] get: on disk, named by no spec

--- What a change reached: the field its payload names it by, or, for an add given only
--- what it was asked to install and what failed, the rest of those.
---@param op string
---@param d pep.OpResult
---@return string[]
local function reached(op, d)
  local field = changes[op].done
  if d[field] then
    return d[field]
  end
  local failed = d.failed or {}
  return vim.tbl_filter(function(name)
    return not vim.list_contains(failed, name)
  end, d.names or {})
end

--- How a vim.pack call went, in one line.
---@param op pep.Op|'delete'
---@param d pep.OpResult
---@return string
function M.summary(op, d)
  local parts = {}
  if op == 'get' then
    parts[1] = ('%s on disk'):format(M.count(d.total or 0, 'plugin'))
    if d.active then
      parts[#parts + 1] = ('%d added this session'):format(d.active)
    end
    local orphans = d.orphans or {}
    if #orphans > 0 then
      parts[#parts + 1] = counted(#orphans, 'orphan', orphans)
    end
  else
    local c = assert(changes[op], 'no summary for ' .. tostring(op))
    local done = reached(op, d)
    local what = d.each and M.count(#done, 'plugin') or counted(#done, 'plugin', done)
    parts[1] = #done == 0 and c.none or ('%s %s'):format(c.verb, what)
    local failed = d.failed or {}
    if #failed > 0 then
      parts[#parts + 1] = ('%s failed: %s'):format(M.count(#failed, 'plugin'), M.list(failed))
    end
  end
  parts[#parts + 1] = ('in %.1fs'):format((d.ms or 0) / 1000)
  local line = table.concat(parts, ' · ')
  if d.restart then
    line = line .. ' · restart to use the new code of what was loaded'
  end
  return line
end

--- How a full get went, in one line. What an update would do is as of the last fetch.
---   got 12 plugins · 2 have an update: a, b · could not read: c · in 0.4s
---   got a: 80642ef → cdb70e5 · 2 branches · 5 tags · in 0.1s
---@param list vim.pack.PlugData[]
---@param ms number
---@param named? boolean it was asked about plugins by name, so say which
---@return string
function M.got(list, ms, named)
  local names, moves, unread = {}, {}, {}
  for _, d in ipairs(list) do
    local name = d.spec.name
    names[#names + 1] = name
    if not (d.branches and d.rev_to) then
      unread[#unread + 1] = name
    elseif d.rev_to ~= d.rev then
      moves[#moves + 1] = name
    end
  end
  local parts = {}
  local d = list[1]
  if named and #list == 1 and #unread == 0 then
    local to = #moves == 1 and ' → ' .. d.rev_to:sub(1, 7) or ', up to date'
    parts = {
      ('got %s: %s%s'):format(names[1], d.rev:sub(1, 7), to),
      #d.branches == 1 and '1 branch' or ('%d branches'):format(#d.branches),
      M.count(#d.tags, 'tag'),
    }
  else
    parts[1] = 'got ' .. (named and counted(#names, 'plugin', names) or M.count(#names, 'plugin'))
    if #moves > 0 then
      parts[#parts + 1] = ('%d %s an update: %s'):format(#moves, #moves == 1 and 'has' or 'have', M.list(moves))
    end
    if #unread > 0 then
      parts[#parts + 1] = 'could not read: ' .. M.list(unread)
    end
  end
  parts[#parts + 1] = ('in %.1fs'):format(ms / 1000)
  return table.concat(parts, ' · ')
end

return M
