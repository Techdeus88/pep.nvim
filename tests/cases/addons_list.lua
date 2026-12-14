-- setup() with a list item among `addons` warns about that item and starts the rest.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local addon = require('pep.addon')

local ok, err = pcall(require('pep').setup, { confirm = false, specs = {}, addons = { 'ui', stats = true } })

H.after_startup(function()
  H.eq({ ok, err }, { true, nil }, 'setup() did not raise')
  H.eq(H.noted('`addons` takes names'), true, 'the list item was reported')
  H.eq({ addon.running.stats ~= nil, addon.running.ui }, { true, nil }, 'stats started; the list item did not')
end)
