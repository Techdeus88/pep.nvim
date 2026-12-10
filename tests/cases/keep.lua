-- What pep keeps itself (itself, its extensions) updates in the background: every fetch
-- at once, then one quiet offline vim.pack.update of those behind.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local async = require('pep.async')
local disk = require('pep.disk')
local keep = require('pep.keep')

local src, dir = H.own('gamma')
pep.setup({ confirm = false, specs = { { { src, name = 'gamma', cmd = 'GammaGo' } } } })

H.after_startup(function()
  local path = vim.fs.joinpath(disk.dir, 'gamma')
  -- As keep.collect() finds pep in vim.pack's folder.
  keep.kept = { gamma = { src = src, path = path } }
  H.commit(dir, 'new')
  local head = H.sh({ 'git', 'rev-parse', 'HEAD' }, dir)
  local first = keep.update()
  H.eq(keep.update(), first, 'asked again meanwhile: the same update')
  local moved, errs = H.task(
    ---@async
    function()
      return async.await(first)
    end
  )
  H.eq(errs, {}, 'no errors')
  H.eq(moved, { gamma = head }, 'it moved to what it fetched')
  H.eq(H.sh({ 'git', 'rev-parse', 'HEAD' }, path), head, 'on disk')
  moved = H.task(
    ---@async
    function()
      return async.await(keep.update())
    end
  )
  H.eq(moved, {}, 'up to date: nothing moves')
end)
