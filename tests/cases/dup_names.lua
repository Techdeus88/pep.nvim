-- A name given twice is one name: the repo lock is taken once, so an update that names
-- a plugin twice ends, and the plugin's repo is free for what comes after.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local async, disk = require('pep.async'), require('pep.disk')

local src, dir = H.own('gamma')
pep.setup({ confirm = false, specs = { { src, name = 'gamma', cmd = 'GammaGo' } } })

H.after_startup(function()
  local found, unknown = require('pep.command').plugins({ 'gamma', 'nope', 'gamma', 'nope' })
  H.eq({ #found, unknown }, { 1, { 'nope' } }, 'command.plugins names each once')

  local order = {}
  H.task(
    ---@async
    function()
      async.with_repos({ 'gamma', 'gamma' }, function()
        order[#order + 1] = 'held'
      end)
    end
  )
  H.eq(order, { 'held' }, 'with_repos takes a lock named twice once')

  H.commit(dir, 'new')
  local t = async.spawn('dup update', function()
    return disk.update({ 'gamma', 'gamma' }, { force = true })
  end)
  H.wait(function()
    return t:completed()
  end, 'an update naming gamma twice', 10000)

  local t2 = async.spawn('after', function()
    return disk.update({ 'gamma' }, { force = true })
  end)
  H.wait(function()
    return t2:completed()
  end, 'the next update of gamma', 10000)
end)
