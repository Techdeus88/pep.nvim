-- An update waits on the repo's lock while a check fetches that repo, with no polling,
-- then moves the plugin and says so. git.look sees where an update would go.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local async = require('pep.async')
local disk = require('pep.disk')
local git = require('pep.git')
local events = require('pep.events')

local src, dir = H.own('gamma')
local updated
events.on('Updated', function(d)
  updated = d
end)
pep.setup({ confirm = false, specs = { { { src, name = 'gamma', cmd = 'GammaGo' } } } })

H.after_startup(function()
  local gamma = H.plugin('gamma')
  local before = disk.rev(gamma)
  H.commit(dir, 'new')
  local head = H.sh({ 'git', 'rev-parse', 'HEAD' }, dir)

  local look = H.task(
    ---@async
    function()
      H.eq(git.fetch(gamma.path).code, 0, 'a fetch')
      return git.look(gamma.path)
    end
  )
  H.eq({ look.rev, look.rev_to }, { before, head }, 'look: where it is, and where an update goes')

  local order = {}
  local check = async.spawn(
    'check',
    ---@async
    function()
      async.with_repos(
        { 'gamma' },
        ---@async
        function()
          order[#order + 1] = 'fetch starts'
          async.sleep(200)
          order[#order + 1] = 'fetch ends'
        end
      )
    end
  )
  local update = async.spawn(
    'update',
    ---@async
    function()
      local ok, err = disk.update({ 'gamma' }, { force = true })
      order[#order + 1] = 'updated'
      return ok, err
    end
  )
  H.eq(order, { 'fetch starts' }, 'the update waits for the fetch of its repo')
  H.eq(select(2, update:pwait(10000)), true, 'then runs')
  check:wait(1000)
  H.eq(order, { 'fetch starts', 'fetch ends', 'updated' }, 'in that order')
  H.eq(disk.rev(gamma), head, 'and moved the plugin')
  H.eq(updated.updated, { 'gamma' }, 'Updated names it')
  H.eq(H.noted('updated 1 plugin: gamma'), true, 'and the report says so')
end)
