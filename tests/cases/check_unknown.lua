-- pep.check() names the plugins it was given that there are none of, as :Pep check does,
-- and checks the others. With none left it checks nothing, rather than say all is up to date.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events = require('pep'), require('pep.events')

local checks = 0
for _, name in ipairs({ 'Checking', 'Checked' }) do
  events.on(name, function()
    checks = checks + 1
  end)
end
pep.setup({ confirm = false, specs = { { { H.src('gamma'), cmd = 'GammaGo' } } } })

H.after_startup(function()
  local warn = vim.log.levels.WARN
  for _, given in ipairs({ 'typo', { 'typo', 'typo' } }) do
    for _, opts in ipairs({ {}, { offline = true } }) do
      H.notes = {}
      local res = pep.check(given, opts):wait(10000)
      H.eq({ res.names, res.updates, res.failed }, { {}, {}, {} }, 'an empty result')
      H.eq(H.notes, { { msg = 'check(): no plugin typo', level = warn } }, 'which says why, and only that')
    end
  end
  H.eq(checks, 0, 'nothing was checked')

  H.notes = {}
  H.eq(pep.check({ 'typo', 'gamma', 'nope', 'gamma' }):wait(10000).names, { 'gamma' }, 'the one there is, once')
  H.eq(H.notes[1], { msg = 'check(): no plugin typo, nope', level = warn }, 'and every one there is not')
  H.eq(H.noted('^1 plugin up to date · in'), true, 'the check says how it went')
end)
