-- A plugin whose load failed loads again when you ask for it by name: pep.load() or
-- :Pep load. A trigger or a dependent that asks again does not retry it on its own.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local loader = require('pep.loader')

local calls = 0
pep.setup({
  confirm = false,
  specs = {
    {
      H.src('gamma'),
      load = 'now',
      config = function()
        calls = calls + 1
        if calls < 3 then
          error('boom ' .. calls)
        end
      end,
    },
  },
})

H.after_startup(function()
  local p = H.plugin('gamma')
  H.eq({ p.state, p.failed_in, calls }, { 'failed', 'load', 1 }, 'the first load failed')
  H.eq(H.noted('boom 1'), true, 'the failure was reported')

  local again = H.task(
    ---@async
    function()
      return select(2, require('pep.async').pawait(loader.load(p, 'dep of x')))
    end
  )
  H.eq({ again, p.state, calls }, { false, 'failed', 1 }, 'a load nobody asked for by name does not retry')

  H.eq({ pep.load('gamma'), p.state, calls }, { false, 'failed', 2 }, 'pep.load() tries again')
  H.eq(H.noted('boom 2'), true, 'the second failure was reported')

  vim.cmd('Pep load gamma')
  H.wait(function()
    return p.state == 'loaded'
  end, ':Pep load to load it')
  H.eq({ calls, p.err, p.failed_in }, { 3, nil, nil }, ':Pep load tried again and it loaded')
end)
