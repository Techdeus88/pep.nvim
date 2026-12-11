-- phases: 2
-- The session's first install, once the UI is up, is pep's: it clones in tasks of its
-- own, writes the lockfile, fires vim.pack's events, and :Pep cancel stops a clone.
-- Phase 1, a first start: beta.nvim's clone hangs and is cancelled; the rest install,
-- and vim.pack takes them as its own. pep.install() then gets beta through vim.pack.
-- Phase 2, a new machine with your lockfile: gamma installs at the commit the lockfile
-- records, not its newest; beta is cancelled again, and the lockfile keeps its commit
-- although vim.pack, which never saw it, rewrites the lockfile.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events, disk = require('pep'), require('pep.events'), require('pep.disk')
local git = require('pep.git')

local gamma_src, gamma_dir = H.own('gamma')
local locked_before
if H.phase == 2 then
  locked_before = vim.json.decode(table.concat(vim.fn.readfile(disk.lockfile()), '\n')).plugins
  vim.fn.delete(vim.fs.joinpath(disk.dir, 'gamma'), 'rf')
  vim.fn.delete(vim.fs.joinpath(disk.dir, 'beta.nvim'), 'rf')
end

pep.ui_coming = function()
  return true
end

-- beta's clone hangs, killably, until :Pep cancel; vim.pack runs its own git.
local hang = true
local run = git.run
---@async
---@diagnostic disable-next-line: duplicate-set-field
git.run = function(args, cwd, opts)
  if hang and args[1] == 'clone' and args[#args]:find('beta%.nvim$') then
    require('pep.async').system({ 'sleep', '30' }, { group = true })
  end
  return run(args, cwd, opts)
end

local seen = { pre = {}, changed = {} }
vim.api.nvim_create_autocmd({ 'PackChangedPre', 'PackChanged' }, {
  callback = function(ev)
    local list = ev.event == 'PackChangedPre' and seen.pre or seen.changed
    list[#list + 1] = ev.data.kind .. ' ' .. ev.data.spec.name
  end,
})
events.on('Installed', function(d)
  seen.failed = d.failed
end)

pep.setup({
  confirm = false,
  specs = {
    { { H.src('early'), load = 'now' }, { H.src('beta.nvim') }, { gamma_src, name = 'gamma', cmd = 'GammaGo' } },
  },
})

local function lock()
  return vim.json.decode(table.concat(vim.fn.readfile(disk.lockfile()), '\n')).plugins
end

local function on_disk(name)
  return vim.uv.fs_stat(vim.fs.joinpath(disk.dir, name)) ~= nil
end

--- UIEnter, then cancel beta once it is the only clone left.
local function cancel_beta()
  vim.api.nvim_exec_autocmds('UIEnter', {})
  local clone = require('pep.clone')
  H.wait(function()
    return vim.deep_equal(clone.names(), { 'beta.nvim' })
  end, 'beta to be the one clone left', 10000)
  local t = vim.uv.hrtime()
  vim.cmd('Pep cancel beta.nvim')
  H.wait(function()
    return seen.failed ~= nil
  end, 'the batch to end')
  H.eq((vim.uv.hrtime() - t) / 1e6 < 3000, true, 'a cancel stops the clone at once')
  H.eq(seen.failed, { 'beta.nvim' }, 'beta did not install')
  H.eq(H.noted('^cancelling: beta%.nvim'), true, ':Pep cancel says what it stops')
  H.eq(H.noted('`beta%.nvim`: cancelled'), true, 'the install report says why')
  H.eq(on_disk('beta.nvim'), false, 'and nothing of it is left on disk')
  H.eq(H.plugin('beta.nvim').failed_in, 'install', 'its install failed')
  H.eq(vim.tbl_contains(seen.pre, 'install beta.nvim'), true, 'PackChangedPre came for it')
  H.eq(vim.tbl_contains(seen.changed, 'install beta.nvim'), false, 'PackChanged did not')
  H.wait(function()
    return disk.idle()
  end, 'vim.pack to be set up')
end

--- What pep cloned, vim.pack takes as its own.
local function tracked(names)
  local ok, list = H.task(
    ---@async
    function()
      return disk.get(nil, { info = false })
    end
  )
  H.eq(ok, true, 'vim.pack.get')
  local have = {}
  for _, d in ipairs(list) do
    have[d.spec.name] = d.rev
  end
  for _, name in ipairs(names) do
    H.eq(have[name] ~= nil and have[name] == disk.rev(H.plugin(name)), true, name .. " is vim.pack's, at its commit")
  end
end

--- pep.install() gets beta through vim.pack, now that it has read the lockfile.
local function install_beta()
  hang = false
  H.task(
    ---@async
    function()
      require('pep.async').await(pep.install())
    end
  )
  H.wait(function()
    return H.plugin('beta.nvim').state == 'pending'
  end, 'beta to install', 10000)
  H.eq(on_disk('beta.nvim'), true, 'beta is on disk')
  H.eq(lock()['beta.nvim'].rev, disk.rev(H.plugin('beta.nvim')), 'at the commit the lockfile records')
end

H.after_startup(function()
  if H.phase == 1 then
    cancel_beta()
    H.eq(vim.tbl_contains(seen.changed, 'install early'), true, 'PackChanged came for what pep installed')
    H.eq(H.plugin('early').state, 'loaded', 'which then started')
    local l = lock()
    H.eq(l.gamma.rev, disk.rev(H.plugin('gamma')), 'the lockfile records what pep checked out')
    H.eq(l.gamma.src, gamma_src, 'and where from')
    H.eq(l['beta.nvim'], nil, 'and nothing for beta')
    tracked({ 'early', 'gamma' })
    vim.cmd('Pep cancel')
    H.eq(H.noted('^nothing to cancel'), true, 'with nothing installing, :Pep cancel says so')
    install_beta()
    -- gamma's origin moves on: the next phase installs it from the lockfile.
    H.commit(gamma_dir, 'newer')
    return
  end

  H.eq(H.plugin('early').state, 'registered', 'a locked plugin is missing: everything waits for the UI')
  cancel_beta()
  local gamma = H.plugin('gamma')
  H.eq(disk.rev(gamma), locked_before.gamma.rev, 'gamma installs at the commit the lockfile records')
  H.eq(disk.rev(gamma) ~= H.sh({ 'git', 'rev-parse', 'HEAD' }, gamma_dir), true, 'not its newest')
  tracked({ 'early', 'gamma' })
  H.eq(lock()['beta.nvim'], locked_before['beta.nvim'], 'the lockfile keeps beta at its commit')
  install_beta()
end)
