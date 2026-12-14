-- phases: 2
-- Each session logs to a file of its own in the log folder's pep/, named by when it
-- started, so the names sort by time. Phase 2 starts with the names of these seconds taken,
-- as by another session, and with old files beyond `keep`: the oldest go, by when each was
-- written, names of the old kind too.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local dir = vim.fs.joinpath(vim.fn.stdpath('log') --[[@as string]], 'pep')

---@return string[]
local function files()
  local res = {}
  for name in vim.fs.dir(dir) do
    res[#res + 1] = name
  end
  return res
end

---@type table<string, string>
local taken = {}
local old = {} ---@type string[]
if H.phase == 2 then
  H.eq(#files(), 1, 'the session before left its file')
  -- This second's and the next few, should one turn before pep loads.
  for at = os.time(), os.time() + 3 do
    local name = os.date('pep-%Y-%m-%d-%H%M%S.log', at) --[[@as string]]
    H.write(vim.fs.joinpath(dir, name), { 'theirs' })
    taken[name] = 'theirs'
  end
  -- Older than all of those: a day ago and before, some named the old way.
  for i = 1, 6 do
    local name = i % 2 == 0 and ('pep0%d-01-25-10:00.log'):format(i) or ('pep-2025-01-0%d-100000.log'):format(i)
    local path = vim.fs.joinpath(dir, name)
    H.write(path, { 'old' })
    local t = os.time() - 86400 * i
    vim.uv.fs_utime(path, t, t)
    old[#old + 1] = name
  end
end
local before = files()

local log = require('pep.log')
-- What is newer than the old files (the session before's, the taken: one may be both, from
-- the same second), this one's and the two newest old ones.
log.keep = #before - #old + 1 + 2
H.eq(files(), before, 'no file until something is logged')
log.log('INFO', 'pep', 'mine')
require('pep').setup({ confirm = false, disable_runtime = {}, specs = {} })

H.after_startup(function()
  H.wait(function()
    return vim.uv.fs_stat(log.path) ~= nil and table.concat(vim.fn.readfile(log.path)):find('mine', 1, true) ~= nil
  end, 'the line in the log')
  if H.phase == 2 then
    H.eq(#files(), log.keep, 'the oldest beyond `keep` went')
    for i, name in ipairs(old) do
      H.eq(vim.uv.fs_stat(vim.fs.joinpath(dir, name)) ~= nil, i <= 2, 'old file ' .. name)
    end
  else
    H.eq(#files(), #before + 1, 'one new file')
  end
  H.eq(vim.fs.dirname(log.path), vim.fs.normalize(dir), "in the log folder's pep/")
  local name = vim.fs.basename(log.path)
  local want = '^pep%-%d%d%d%d%-%d%d%-%d%d%-%d%d%d%d%d%d' .. (H.phase == 2 and '%-2' or '') .. '%.log$'
  H.eq(name:find(want) ~= nil, true, 'named by when it started: ' .. name)
  for other, text in pairs(taken) do
    H.eq(vim.fn.readfile(vim.fs.joinpath(dir, other)), { text }, "the other session's file is left alone")
  end

  vim.cmd('Pep log')
  H.eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), name, ':Pep log opens it')
end)
