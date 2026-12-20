-- An update that waits for a check's fetch of its repo settles what the check found: what
-- the check read before the plugin moved is never kept after it.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, async, events = require('pep'), require('pep.async'), require('pep.events')
local git = require('pep.git')

local src, dir = H.own('gamma')
pep.setup({ confirm = false, specs = { { { src, name = 'gamma', cmd = 'GammaGo' } } } })

H.after_startup(function()
  local moved, slowed = false, false
  events.on('Pack', function(d)
    moved = moved or d.kind == 'update'
  end)
  -- A slow git: the check's last question is answered once the update is over, or after a
  -- second when the update waits for it.
  local run = git.run
  ---@async
  ---@diagnostic disable-next-line: duplicate-set-field
  git.run = function(args, ...)
    local r = run(args, ...)
    if args[1] == 'rev-list' then
      slowed = true
      for _ = 1, 100 do
        if moved then
          break
        end
        async.sleep(10)
      end
    end
    return r
  end

  H.commit(dir, 'new')
  local task = pep.check('gamma')
  vim.cmd('Pep! update gamma')
  H.wait(function()
    return task:completed() and H.noted('^updated 1 plugin: gamma')
  end, 'the check and the update', 15000)
  H.eq({ slowed, moved }, { true, true }, 'the check found an update, and it was applied')
  H.eq(pep.updates(), {}, 'so there is none left to list')
end)
