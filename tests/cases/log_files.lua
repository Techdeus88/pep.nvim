-- phases: 2
-- Each session logs to a file of its own in the log folder's pep/, named by when it
-- started. Phase 2 starts with the names of this minute taken, as by another session.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local dir = vim.fs.joinpath(vim.fn.stdpath('log') --[[@as string]], 'pep')
local colon = vim.fn.has('win32') == 1 and '-' or ':'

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
if H.phase == 2 then
  H.eq(#files(), 1, 'the session before left its file')
  -- This minute's and the next, should it turn before pep loads.
  for _, at in ipairs({ os.time(), os.time() + 60 }) do
    local name = os.date('pep%d-%m-%y-%H' .. colon .. '%M.log', at) --[[@as string]]
    H.write(vim.fs.joinpath(dir, name), { 'theirs' })
    taken[name] = 'theirs'
  end
end
local before = files()

local log = require('pep.log')
H.eq(files(), before, 'no file until something is logged')
log.log('INFO', 'pep', 'mine')
require('pep').setup({ confirm = false, disable_runtime = {}, specs = {} })

H.after_startup(function()
  H.wait(function()
    return vim.uv.fs_stat(log.path) ~= nil and table.concat(vim.fn.readfile(log.path)):find('mine', 1, true) ~= nil
  end, 'the line in the log')
  H.eq(#files(), #before + 1, 'one new file')
  H.eq(vim.fs.dirname(log.path), vim.fs.normalize(dir), "in the log folder's pep/")
  local name = vim.fs.basename(log.path)
  local want = '^pep%d%d%-%d%d%-%d%d%-%d%d' .. vim.pesc(colon) .. '%d%d' .. (H.phase == 2 and '%-2' or '') .. '%.log$'
  H.eq(name:find(want) ~= nil, true, 'named by when it started: ' .. name)
  for other, text in pairs(taken) do
    H.eq(vim.fn.readfile(vim.fs.joinpath(dir, other)), { text }, "the other session's file is left alone")
  end

  vim.cmd('Pep log')
  H.eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), name, ':Pep log opens it')
end)
