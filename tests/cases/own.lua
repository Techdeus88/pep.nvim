-- phases: 2
-- pep is one of your plugins: a record of its own, loaded at start, timed by setup(), in
-- the counts and in stats(), checked and updated with the rest. A spec of yours for it
-- merges into its own.
-- Phase 1: pep in vim.pack's folder, as the bootstrap clones it: vim.pack keeps it, and
-- its lockfile entry is seeded. Phase 2: pep run from a checkout elsewhere: a `dir` plugin.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local own = require('pep.own')
local disk = require('pep.disk')

own.enabled = true
local clone = vim.fs.joinpath(disk.dir, 'pep.nvim')
if H.phase == 1 then
  -- As the bootstrap does: git clone, no vim.pack.
  vim.fn.mkdir(disk.dir, 'p')
  H.sh({ 'git', 'clone', '-q', H.root, clone })
  pep.own_dir = clone
end

pep.setup({
  confirm = false,
  specs = {
    {
      -- Its config looks at pep's load time: set before any plugin of yours loads.
      {
        H.src('alpha.nvim'),
        load = 'now',
        config = function()
          vim.g.pep_timed = require('pep').plugin('pep.nvim').load_ms ~= nil
        end,
      },
      { H.src('beta.nvim'), cmd = 'BetaGo' },
      -- Yours for pep: it merges into pep's own.
      -- `cond` false does not turn it off: it is running.
      H.phase == 1 and {
        'file://' .. H.root,
        name = 'pep.nvim',
        version = 'main',
        cond = function()
          return false
        end,
      } or nil,
    },
  },
})

---@param task vim.async.Task
local function result(task)
  return (task:wait(15000))
end

H.after_startup(function()
  local p = H.plugin('pep.nvim')
  H.eq(pep.plugins()[1], p, 'its record comes first')
  H.eq({ p.state, p.reason, p.order }, { 'loaded', 'start', 0 }, 'loaded at start, before all else')
  H.eq(type(p.load_ms) == 'number' and p.load_ms > 0, true, 'its load time is setup()')
  H.eq(pep.base_stats().count, 3, 'counted with your plugins')
  H.eq(vim.g.pep_timed, true, 'its time is set before your plugins load, so none counts twice')
  local s0 = pep.stats()
  H.eq(s0.now + s0.later + s0.trigger + s0.disabled, s0.count, 'counted once by how it loads')

  local s = pep.stats()
  H.eq(s.loads[1].name, 'pep.nvim', 'first of the loads')
  H.eq(s.loads[1].ms, p.load_ms, 'with that time')
  H.eq(s.plugins[1].name, 'pep.nvim', 'and among every plugin')

  -- Never deleted: it runs this.
  H.eq(result(pep.delete('pep.nvim', { force = true })), {}, 'delete() leaves it')
  H.eq(H.noted('^delete%(%): pep%.nvim is pep itself'), true, 'and says why')

  if H.phase == 2 then
    H.eq(p.dir, vim.fs.normalize(H.root), 'a checkout of yours: a dir plugin')
    -- vim.pack never installed it: update() says so rather than raise.
    H.eq(result(pep.update('pep', { force = true })), false, 'update() of pep from a checkout')
    H.eq(H.noted('^update%(%): pep runs from .*, which vim%.pack does not update'), true, 'says why')
    H.eq(H.noted('^update: '), false, 'and vim.pack is not asked')
    -- Phase 1's clone is still in vim.pack's folder, but this session never hands it over.
    H.eq(vim.pack.get({ 'pep.nvim' }, { info = false })[1].active, false, 'vim.pack is not given it')
    return
  end

  H.eq({ p.dir, p.path }, { nil, clone }, 'in vim.pack folder')
  H.eq(p.version, 'main', 'your spec merged into its own')
  H.eq(H.noted('^`pep%.nvim`: pep is running, so `enabled` and `cond` do not apply'), true, 'its cond is ignored')
  H.eq(H.task(disk.locked)['pep.nvim'], H.sh({ 'git', 'rev-parse', 'HEAD' }, clone), 'in the lockfile, at its commit')
  H.eq(vim.pack.get({ 'pep.nvim' }, { info = false })[1].active, true, 'vim.pack has it')
  H.eq(H.noted('repaired'), false, 'and says nothing of a repair')
  H.eq(H.task(disk.orphans), {}, 'no stray')

  -- `pep` is its alias.
  H.eq(result(pep.update('pep', { force = true })), true, 'update() of pep')
  H.eq(H.noted('^update%(%): no plugin'), false, 'pep names it')
end)
