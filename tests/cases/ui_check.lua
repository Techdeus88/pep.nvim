-- phases: 2
-- Opening the drawer checks for updates: a full check when the last is an hour old, kept in
-- pep/state.json for every Neovim to see; in between, a comparison with what was last
-- fetched, without the network.
-- Phase 1, a first start: what was just cloned is not checked, and counts as a check.
-- Phase 2, the next one.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events = require('pep'), require('pep.events')
require('pep.git').fetch_retry = { tries = 1, delay = 1 }

local src, dir = H.own('gamma')
local beta_src, beta_dir = H.own('beta.nvim')
local file = vim.fs.joinpath(vim.fn.stdpath('state') --[[@as string]], 'pep', 'state.json')

local seen = { checking = 0, full = 0, offline = 0 }
events.on('Checking', function()
  seen.checking = seen.checking + 1
end)
events.on('Checked', function(d)
  local kind = d.offline and 'offline' or 'full'
  seen[kind] = seen[kind] + 1
end)

pep.setup({
  confirm = false,
  addons = { ui = true, updates = true },
  specs = { { { src, name = 'gamma', cmd = 'GammaGo' }, { beta_src, name = 'beta.nvim', cmd = 'BetaGo' } } },
})

---@return string
local function text()
  return vim.trim(table.concat(vim.fn.readfile(file), '\n'))
end
---@return integer
local function last()
  return vim.json.decode(text()).checker.last_check
end
---@param seconds integer
---@return integer at
local function age(seconds)
  local at = os.time() - seconds
  H.write(file, { vim.json.encode({ checker = { last_check = at }, other = 'kept' }) })
  return at
end
--- Close it if it is open, then open it, and wait for what that checks.
---@param kind 'full'|'offline'
local function open(kind)
  pep.close()
  H.wait(function()
    return vim.fn.bufexists('pep://drawer') == 0
  end, 'the drawer to close')
  local n = seen[kind] + 1
  pep.open()
  H.wait(function()
    return seen[kind] == n
  end, ('opening it to check (%s)'):format(kind), 15000)
  -- Its last steps come right after Checked.
  vim.wait(100)
end
---@return integer?
local function behind()
  local u = pep.updates().gamma
  return u and u.commits
end

H.after_startup(function()
  if H.phase == 1 then
    H.wait(function()
      return vim.uv.fs_stat(file) ~= nil and text() ~= ''
    end, 'the first start to keep its time')
    H.eq(text():match('^{"checker":{"last_check":%d+}}$') ~= nil, true, 'the file: ' .. text())
    H.eq(math.abs(os.time() - last()) < 60, true, 'the time is now')
    pep.open()
    vim.wait(500)
    H.eq(seen, { checking = 0, full = 0, offline = 0 }, 'a first start checks nothing')
    return
  end

  -- Within the hour.
  H.commit(dir, 'one')
  local at = age(1800)
  open('offline')
  H.eq({ seen.checking, behind() }, { 0 }, 'no fetch, so nothing new is known')
  H.sh({ 'git', 'fetch', '-q', 'origin' }, H.plugin('gamma').path)
  open('offline')
  H.eq(behind(), 1, 'what something else fetched shows')
  H.eq({ seen.checking, last() }, { 0, at }, 'and the hour goes on')

  -- An hour later, and only once for two opens.
  H.commit(dir, 'two')
  age(3601)
  open('full')
  H.eq({ seen.checking, behind() }, { 1, 2 }, 'it fetches')
  H.eq(math.abs(os.time() - last()) < 60, true, 'and the next hour begins')
  H.eq(vim.json.decode(text()).other, 'kept', 'the rest of the file stays')
  open('offline')
  H.eq({ seen.checking, behind() }, { 1, 2 }, 'opened again, it does not fetch')

  -- The clock was set back, or the file is broken: both are due.
  age(-9000)
  open('full')
  H.write(file, { 'not json' })
  open('full')
  H.eq(math.abs(os.time() - last()) < 60, true, 'a broken file is written anew')

  -- Asked for: some plugins leave the hour alone, all of them begin it again.
  at = age(1800)
  local task = pep.check({ 'gamma' })
  H.wait(function()
    return task:completed()
  end, 'the check of one')
  H.eq(last(), at, 'one plugin is no full check')
  task = pep.check()
  H.wait(function()
    return task:completed()
  end, 'the check of all')
  H.eq(last() > at, true, 'all of them are')

  -- Nothing can be fetched: one warning, and the next open tries again.
  vim.fn.delete(dir, 'rf')
  vim.fn.delete(beta_dir, 'rf')
  at = age(7200)
  H.notes = {}
  open('full')
  H.eq(last(), at, 'a check that fetched nothing does not count')
  local warnings = vim.tbl_filter(function(n)
    return n.level == vim.log.levels.WARN
  end, H.notes)
  H.eq(#warnings, 1, 'one warning for all')
  H.eq(warnings[1].msg:find('^could not check for updates: .') ~= nil, true, warnings[1].msg)
  H.eq(behind(), 2, 'what was known before stays')
  open('full')
end)
