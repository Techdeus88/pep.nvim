-- phases: 4
-- setup()'s options, as given: your `specs` replace the default and never mix with it, one
-- runtime plugin to disable may be a plain string, and `self`, which is gone, says how to pin pep.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

-- What the default `specs` would read.
H.write('lua/plugins/stray.lua', { ('return { %q, cmd = "Stray" }'):format(H.src('beta.nvim')) })

local alpha = { H.src('alpha.nvim'), cmd = 'AlphaCmd' }
local pin = { version = vim.version.range('1.2') }
local given = ({
  { specs = {} },
  { specs = { alpha, name = 'not a list' } },
  { disable_runtime = 'gzip', specs = { { alpha } } },
  { self = pin },
})[H.phase]
given.confirm = false
local default = vim.deepcopy(pep.default_opts)
pep.setup(given)

H.after_startup(function()
  H.eq(pep.default_opts, default, 'the defaults stay as they are')
  local names = vim.tbl_map(function(p) ---@param p pep.Plugin
    return p.name
  end, pep.plugins())
  H.eq(names, ({ {}, { 'alpha.nvim' }, { 'alpha.nvim' }, { 'beta.nvim' } })[H.phase], 'the plugins of your specs only')
  if H.phase == 3 then
    H.eq(pep.runtime_off, { 'gzip' }, 'one as a string')
  elseif H.phase == 4 then
    H.eq(H.noted('^setup%(%): `self` is gone%. pep is one of your plugins: pin it with a spec'), true, 'self says how')
    H.eq(pep.opts.self, nil, 'and is dropped')
  end
end)
