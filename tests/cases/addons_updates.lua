-- Update checks were an add-on once, and are part of pep now. Options that still name it
-- are told so, whatever they gave: nothing fails, and checks are there all the same.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, addon = require('pep'), require('pep.addon')

local ran = false
package.preload['my.updates'] = function()
  ---@async
  return function()
    ran = true
  end
end

--- What was reported since the last call, as { msg, level } pairs.
local function told()
  local notes = H.notes
  H.notes = {}
  return vim.tbl_map(function(n)
    return { n.msg, n.level }
  end, notes)
end

pep.setup({ confirm = false, addons = { stats = true, updates = true }, specs = {} })
local says = {
  { '`updates` is no add-on any more: update checks are part of pep, and always on. Take it out of `addons`', 3 },
}

H.after_startup(function()
  H.eq(told(), says, 'in setup()')
  H.eq({ addon.running.stats ~= nil, addon.running.updates }, { true, nil }, 'the other add-ons start')
  for _, value in ipairs({ false, 'my.updates', { use = 'my.updates' } }) do
    H.eq(pep.addon('updates', value), false, 'never on')
    H.eq(told(), says, 'with ' .. vim.inspect(value))
  end
  H.eq(ran, false, 'yours does not run')
  H.eq({ type(pep.check), pep.updates() }, { 'function', {} }, 'and checks are there')
end)
