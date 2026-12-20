-- pep.check() before setup() says to call that first, as install() does, rather than that
-- all is up to date. After it, one plugin may be given as a plain string, as for get().
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events = require('pep'), require('pep.events')

local checked = {}
events.on('Checked', function(d)
  checked[#checked + 1] = d.names
end)

local early = pep.check()
local before = { early:completed(), vim.deepcopy(H.notes) }
pep.setup({
  confirm = false,
  specs = { { { H.src('gamma'), cmd = 'GammaGo' }, { H.src('alpha.nvim'), cmd = 'AlphaCmd' } } },
})

H.after_startup(function()
  H.eq(before, { true, { { msg = 'check(): call setup() first', level = vim.log.levels.ERROR } } }, 'before setup()')
  H.eq(checked, {}, 'and nothing was checked')

  H.eq(pep.check('gamma'):wait(10000).names, { 'gamma' }, 'one, as a string')
  H.eq(pep.check({ 'gamma' }):wait(10000).names, { 'gamma' }, 'one, in a list')
  H.eq(#pep.check():wait(10000).names, 2, 'every one')
  H.eq(checked, { { 'gamma' }, { 'gamma' }, { 'gamma', 'alpha.nvim' } }, 'each of them a check')
end)
