-- phases: 2
-- pep.clean() and pep.delete() before setup() say to call that first, and delete nothing.
-- Before setup() no spec is read, so every plugin on disk would look like a stray.
-- Phase 1 installs; phase 2 asks before setup(), with force.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, disk = require('pep'), require('pep.disk')

local before
if H.phase == 2 then
  local cleaned = pep.clean(nil, { force = true })
  local deleted = pep.delete('gamma', { force = true })
  before = { cleaned:wait(5000), deleted:wait(5000), vim.deepcopy(H.notes) }
end
pep.setup({
  confirm = false,
  specs = { { { H.src('gamma'), cmd = 'GammaGo' }, { H.src('alpha.nvim'), cmd = 'AlphaCmd' } } },
})

H.after_startup(function()
  if H.phase == 1 then
    return
  end
  local err = vim.log.levels.ERROR
  H.eq(before, {
    {},
    {},
    { { msg = 'clean(): call setup() first', level = err }, { msg = 'delete(): call setup() first', level = err } },
  }, 'before setup()')
  for _, name in ipairs({ 'gamma', 'alpha.nvim' }) do
    H.eq(vim.uv.fs_stat(vim.fs.joinpath(disk.dir, name)) ~= nil, true, name .. ' is still on disk')
  end
end)
