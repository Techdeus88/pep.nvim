-- phases: 2
-- A plugin no spec names any more is an orphan; deleting it goes through vim.pack, and
-- Deleting and Deleted frame it.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local disk = require('pep.disk')
local events = require('pep.events')

local specs = { { H.src('alpha.nvim'), cmd = 'AlphaCmd' } }
if H.phase == 1 then
  specs[#specs + 1] = { H.src('beta.nvim'), cmd = 'BetaGo' }
end
local deleted
events.on('Deleted', function(d)
  deleted = d
end)
pep.setup({ confirm = false, specs = { specs } })

H.after_startup(function()
  if H.phase == 1 then
    H.eq(#H.task(disk.orphans), 0, 'nothing is an orphan while every spec is there')
    return
  end
  local orphans = H.task(disk.orphans)
  H.eq(
    vim.tbl_map(function(o)
      return o.name
    end, orphans),
    { 'beta.nvim' },
    'the dropped spec leaves an orphan'
  )
  H.eq(
    H.task(
      ---@async
      function()
        return disk.del({ 'beta.nvim' }, { force = true })
      end
    ),
    true,
    'delete it'
  )
  H.eq(vim.uv.fs_stat(vim.fs.joinpath(disk.dir, 'beta.nvim')), nil, 'it is gone from disk')
  H.eq(deleted.deleted, { 'beta.nvim' }, 'Deleted names it')
  H.eq(#H.task(disk.orphans), 0, 'no orphans left')
end)
