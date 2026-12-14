-- phases: 5
-- vim.pack installs, once the UI is up, and one plugin that fails holds up no other. What
-- the lockfile says of it is kept, though vim.pack forgets that.
-- Phase 1, a first start: beta cannot be downloaded; the rest install and start, and
-- pep.install() gets beta later, and runs its build.
-- Phase 2, a new machine with your lockfile: gamma installs at the commit that records, not
-- its newest. beta fails again, and the lockfile keeps its commit.
-- Phase 3, the next start: so beta installs at that commit.
-- Phase 4, its first download fails and the second does not: vim.pack installs its newest
-- commit then, and pep says so.
-- Phase 5, the commit the lockfile records is gone: vim.pack leaves an empty checkout and calls
-- it installed. pep does not, and the next try gets the newest.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events, disk = require('pep'), require('pep.events'), require('pep.disk')

local gamma_src, gamma_dir = H.own('gamma')
local beta_src, beta_dir = H.own('beta.nvim')

---@return table<string, { rev: string, src: string }>
local function lock()
  return vim.json.decode(table.concat(vim.fn.readfile(disk.lockfile()), '\n')).plugins
end
---@param dir string
---@return string
local function newest(dir)
  return H.sh({ 'git', 'rev-parse', 'HEAD' }, dir)
end
---@param name string
---@return boolean
local function on_disk(name)
  return vim.uv.fs_stat(vim.fs.joinpath(disk.dir, name)) ~= nil
end

if H.phase == 5 then
  local l = vim.json.decode(table.concat(vim.fn.readfile(disk.lockfile()), '\n'))
  l.plugins['beta.nvim'].rev = ('1'):rep(40)
  vim.fn.writefile({ vim.json.encode(l) }, disk.lockfile())
end
local before = H.phase > 1 and lock() or {}
if H.phase > 1 then
  vim.fn.delete(vim.fs.joinpath(disk.dir, 'gamma'), 'rf')
  vim.fn.delete(vim.fs.joinpath(disk.dir, 'beta.nvim'), 'rf')
end
local away = H.phase <= 2
if away then
  assert(vim.uv.fs_rename(beta_dir, beta_dir .. '.away'))
end
if H.phase == 4 then
  local system, failed = vim.system, false
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.system = function(cmd, ...)
    if not failed and vim.list_contains(cmd, 'clone') and cmd[#cmd]:find('beta%.nvim$') then
      failed = true
      cmd = vim.list_slice(cmd)
      cmd[#cmd - 1] = 'file:///nowhere'
    end
    return system(cmd, ...)
  end
end

-- Headless Neovim never gets a UI; pretend one is coming, and send UIEnter by hand.
pep.ui_coming = function()
  return true
end
local installed ---@type { names: string[], failed: string[] }?
events.on('Installed', function(d)
  installed = d
end)
local builds = {}
events.on('Build', function(d)
  builds[#builds + 1] = { name = d.plugin.name, ok = d.ok }
end)
pep.setup({
  confirm = false,
  specs = {
    {
      { H.src('early'), load = 'now' },
      { beta_src, name = 'beta.nvim', build = 'touch built' },
      { gamma_src, name = 'gamma', cmd = 'GammaGo' },
    },
  },
})

H.after_startup(function()
  H.eq(H.plugin('early').state, 'registered', 'something is missing: everything waits for the UI')
  vim.api.nvim_exec_autocmds('UIEnter', {})
  H.wait(function()
    return installed ~= nil and H.plugin('early').state == 'loaded' and disk.idle()
  end, 'the batch to install and start', 10000)
  H.eq(H.plugin('gamma').state, 'pending', 'gamma is armed')
  H.eq(lock().gamma.rev, disk.rev(H.plugin('gamma')), 'the lockfile records what is checked out')

  local beta = H.plugin('beta.nvim')
  if H.phase <= 2 then
    H.eq(installed and installed.failed, { 'beta.nvim' }, 'beta did not install')
    H.eq({ beta.state, beta.failed_in, beta.path }, { 'failed', 'install' }, 'and says where it failed')
    H.eq(on_disk('beta.nvim'), false, 'with nothing left on disk')
    H.eq(
      H.noted('^not installed: beta%.nvim\n`beta%.nvim`:\nfatal: .*not appear to be a git'),
      true,
      "and git's reason is reported"
    )
    H.eq(builds, {}, 'no build ran')
    assert(vim.uv.fs_rename(beta_dir .. '.away', beta_dir))
  end

  if H.phase == 5 then
    H.eq(installed and installed.failed, { 'beta.nvim' }, 'beta did not install')
    H.eq({ beta.state, beta.failed_in, on_disk('beta.nvim') }, { 'failed', 'install', false }, 'nothing is left of it')
    H.eq(H.noted('^not installed: beta%.nvim\n`beta%.nvim`:\nfatal: '), true, "git's reason is reported")
    H.eq(builds, {}, 'no build ran')
    H.eq(lock()['beta.nvim'], before['beta.nvim'], 'the lockfile is as it was')
    H.eq(
      { deleted = beta.deleted, said = H.noted('deleted') },
      { said = false },
      'and nothing was deleted, for all you know'
    )
    pep.install()
    H.ready()
    H.wait(function()
      return #builds > 0 and H.plugin('beta.nvim').state == 'loaded'
    end, 'install() to get it', 10000)
    H.eq(lock()['beta.nvim'].rev, newest(beta_dir), 'at its newest')
  elseif H.phase == 1 then
    H.eq(lock()['beta.nvim'], nil, 'the lockfile has nothing for it')
    pep.install()
    H.ready()
    H.wait(function()
      return #builds > 0 and H.plugin('beta.nvim').state == 'loaded'
    end, 'install() to try again', 10000)
    H.eq(builds, { { name = 'beta.nvim', ok = true } }, 'its build runs')
    H.eq(lock()['beta.nvim'].rev, newest(beta_dir), 'and the lockfile has it')
    -- Both move on: from here the lockfile has older commits.
    H.commit(gamma_dir, 'newer')
    H.commit(beta_dir, 'newer')
  elseif H.phase == 4 then
    H.eq(installed and installed.failed, {}, 'it installed')
    H.wait(function()
      return #builds > 0
    end, 'its build')
    H.eq(builds, { { name = 'beta.nvim', ok = true } }, 'which runs once')
    H.eq(disk.rev(beta), newest(beta_dir), 'at its newest commit')
    H.eq(H.noted('`beta%.nvim` is at .* not at the .* your lockfile had'), true, 'and pep says so')
    H.eq(H.noted('`gamma` is at'), false, 'of that one only')
  else
    H.eq(lock().gamma.rev, before.gamma.rev, "gamma is at the lockfile's commit")
    H.eq(lock().gamma.rev ~= newest(gamma_dir), true, 'not its newest')
    H.eq(lock()['beta.nvim'], before['beta.nvim'], 'the lockfile keeps what it says of beta')
    if H.phase == 3 then
      H.eq(disk.rev(beta), before['beta.nvim'].rev, 'and beta installs at that')
    end
    H.eq(H.noted('your lockfile had'), false, 'nothing moved')
  end
end)
