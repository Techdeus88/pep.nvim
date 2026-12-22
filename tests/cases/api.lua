-- phases: 2
-- The plugin API: get, check, update, install, delete, clean, sync, build, stats and log, each
-- taking the same targets: nothing, a name, a src, a spec, a record, or a list of them.
-- Phase 1 installs cmdy, opy and (by install()) oncy too; phase 2's specs drop them: strays.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local targets = require('pep.targets')
local disk = require('pep.disk')

local src, dir = H.own('gamma')
local specs = {
  { H.src('alpha.nvim'), load = 'now' },
  { H.src('beta.nvim'), cmd = 'BetaGo', build = 'echo hi > built.txt' },
  { src, name = 'gamma', cmd = 'GammaGo' },
}
if H.phase == 1 then
  specs[#specs + 1] = { H.src('cmdy'), event = 'User Never' }
  specs[#specs + 1] = { H.src('opy'), event = 'User Never' }
end
pep.setup({ confirm = false, specs = { specs } })

---@param task vim.async.Task
local function result(task)
  return (task:wait(15000))
end
local function on_disk(name)
  return vim.uv.fs_stat(vim.fs.joinpath(disk.dir, name)) ~= nil
end

H.after_startup(function()
  if H.phase == 2 then
    H.eq({ on_disk('cmdy'), on_disk('opy') }, { true, true }, 'strays from phase 1')

    -- clean() of one stray leaves the other; one your specs list is no stray.
    H.eq(result(pep.clean('cmdy', { force = true })), { 'cmdy' }, 'clean() of one')
    H.eq({ on_disk('cmdy'), on_disk('opy') }, { false, true }, 'only that one')
    H.eq(result(pep.clean({ 'alpha.nvim' }, { force = true })), {}, 'one in your specs')
    H.eq(H.noted('^clean: alpha%.nvim is in your specs'), true, 'says so')
    H.eq(on_disk('alpha.nvim'), true, 'and keeps it')

    -- sync() installs, cleans the rest, and says what it did.
    local done = result(pep.sync({ force = true }))
    -- oncy too: phase 1's install() added it, and no spec names it now.
    H.eq(done.deleted, { 'oncy', 'opy' }, 'sync() cleans')
    H.eq({ on_disk('oncy'), on_disk('opy') }, { false, false }, 'both gone')
    return
  end

  -- Every form of target comes to the same names.
  H.eq(targets.names(nil), nil, 'nothing: every plugin')
  H.eq(targets.names('gamma'), { 'gamma' }, 'a name')
  H.eq(targets.names('owner/beta.nvim'), { 'beta.nvim' }, 'an owner/repo')
  H.eq(targets.names(H.src('alpha.nvim')), { 'alpha.nvim' }, 'a URL')
  H.eq(targets.names({ src, name = 'gamma' }), { 'gamma' }, 'a spec')
  H.eq(targets.names({ name = 'gamma' }), { 'gamma' }, 'a spec that only names it')
  H.eq(targets.names(pep.plugin('beta.nvim')), { 'beta.nvim' }, 'a record')
  H.eq(
    targets.names({ 'gamma', { H.src('alpha.nvim') }, pep.plugin('gamma'), 'beta.nvim' }),
    { 'gamma', 'alpha.nvim', 'beta.nvim' },
    'a list, each once'
  )
  H.eq(select(2, targets.names({ 'gamma', 42 })), { 42 }, 'what is not a target')

  -- get() and check() take them too.
  H.eq(result(pep.get(pep.plugin('gamma')))[1].spec.name, 'gamma', 'get() of a record')
  H.eq(#result(pep.get({ 'gamma', 'beta.nvim' })), 2, 'get() of a list')

  -- update() of a spec moves it, and says whether vim.pack went through.
  local before = disk.rev(H.plugin('gamma'))
  H.commit(dir, 'new')
  local head = H.sh({ 'git', 'rev-parse', 'HEAD' }, dir)
  H.eq(result(pep.update({ src, name = 'gamma' }, { force = true })), true, 'update() of a spec')
  H.plugin('gamma').rev = nil
  H.eq({ before ~= head, disk.rev(H.plugin('gamma')) }, { true, head }, 'it moved')
  H.eq(result(pep.update('nope')), false, 'update() of none of yours')
  H.eq(H.noted('^update%(%): no plugin nope'), true, 'says so')

  -- install() of a spec no plugin has adds it; of one on disk, says so.
  local added = pep.install({ { H.src('oncy'), event = 'User Never' }, 'alpha.nvim' })
  H.wait(function()
    return added:completed()
  end, 'install() of a new spec')
  H.eq({ H.plugin('oncy') ~= nil, on_disk('oncy') }, { true, true }, 'it is added and installed')
  result(pep.install('alpha.nvim'))
  H.eq(H.noted('^nothing to install: alpha%.nvim is on disk'), true, 'install() of one on disk')

  -- A name no plugin has: reported, and the task gives nothing, not another one's result.
  H.eq(result(pep.install('typo')), {}, 'install() of an unknown name gives nothing')
  -- In a list of one it is still a name, never a spec to clone.
  H.eq(result(pep.install({ 'typo' })), {}, 'nor in a list of one')
  H.eq(H.plugin('typo'), nil, 'no record for it')
  H.eq(#vim.tbl_filter(function(n)
    return n.msg:find('^install%(%): no plugin typo') ~= nil
  end, H.notes), 2, 'each says so')

  -- delete() of a record; with nothing named, it deletes nothing.
  result(pep.delete())
  H.eq(H.noted('^delete%(%): which plugins'), true, 'delete() asks which')
  H.eq(result(pep.delete(pep.plugin('beta.nvim'), { force = true })), { 'beta.nvim' }, 'delete() of a record')
  H.eq(on_disk('beta.nvim'), false, 'beta is gone')
  H.eq(pep.del, pep.delete, 'del() is delete()')
  result(pep.install('beta.nvim'))
  H.eq(on_disk('beta.nvim'), true, 'install() of it brings it back')

  -- build(): these, or every plugin with one.
  local built = vim.fs.joinpath(disk.dir, 'beta.nvim', 'built.txt')
  H.wait(function()
    return vim.uv.fs_stat(built) ~= nil and not require('pep.build').running(H.plugin('beta.nvim'))
  end, 'the build at install')
  os.remove(built)
  H.eq(result(pep.build(pep.plugin('beta.nvim'))), { built = { 'beta.nvim' }, failed = {} }, 'build() of a record')
  H.eq(vim.uv.fs_stat(built) ~= nil, true, 'it ran')
  H.eq(H.noted('^built 1 plugin: beta%.nvim · in '), true, 'and says so')
  H.eq(result(pep.build('gamma')), { built = {}, failed = {} }, 'build() of one without')
  H.eq(H.noted('^build%(%): gamma has no build'), true, 'says so')
  os.remove(built)
  H.eq(result(pep.build()).built, { 'beta.nvim' }, 'build() of all')
  H.eq(vim.uv.fs_stat(built) ~= nil, true, 'ran again')

  -- stats(): startup, count, and every plugin with its load times.
  local s = pep.stats()
  H.eq(s.count, #pep.plugins(), 'every plugin counted')
  H.eq(#s.plugins, #pep.plugins(), 'every plugin listed')
  local alpha = vim.iter(s.plugins):find(function(p)
    return p.name == 'alpha.nvim'
  end)
  H.eq(
    { alpha.state, type(alpha.ms), type(alpha.packadd), type(alpha.config) },
    { 'loaded', 'number', 'number', 'number' },
    'a loaded one, with its times'
  )
  local beta = vim.iter(s.plugins):find(function(p)
    return p.name == 'beta.nvim'
  end)
  H.eq({ beta.state, beta.ms }, { 'pending', nil }, 'one not loaded, without')
  H.eq(s.loads[1].name, 'alpha.nvim', 'loads, in order')
  H.eq(s.loaded, #s.loads, 'loaded counts them')
  H.eq(type(s.startup_ms), 'number', 'and the startup time')
  H.eq(pep.stats({ plugins = true }).plugins[1].spec ~= nil, true, 'records with plugins = true')

  -- log(): one entry or a list, to the session's log; notify reports it as well.
  local path = pep.log({ 'first line', { msg = 'second line', level = 'warn', scope = 'mine' } })
  H.eq(path, require('pep.log').path, 'log() gives the path')
  pep.log({ answer = 42 }, { scope = 'tbl' })
  pep.log('on screen too', { notify = true, level = vim.log.levels.WARN })
  H.eq(H.noted('^on screen too$'), true, 'notify reports it')
  H.wait(function()
    local f = io.open(path)
    local text = f and f:read('*a') or ''
    if f then
      f:close()
    end
    return text:find('INFO  %[user%] first line')
      and text:find('WARN  %[mine%] second line')
      and text:find('%[tbl%] { answer = 42 }')
  end, 'the log file')
  H.eq(pep.log(), path, 'with nothing to log, the path')
end)
