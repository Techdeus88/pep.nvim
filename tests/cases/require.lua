-- require() of a lazy plugin's module loads it when the load needs nothing to wait for:
-- from init.lua, after an add() once it has registered, and from inside another plugin's config,
-- which runs in a task. A require() that would wait on itself (A's config needs C, which
-- needs A) is refused at once rather than hanging.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

pep.setup({
  confirm = false,
  specs = {
    {
      { H.src('modly'), cmd = 'ModlyGo' },
      { H.src('twin.nvim'), cmd = 'TwinGo' },
      {
        H.src('beta.nvim'),
        load = 'now',
        ---@async
        config = function()
          vim.async.sleep(10)
          vim.g.beta_twin = require('twin').top
        end,
      },
      {
        H.src('alpha.nvim'),
        cmd = 'AlphaCmd',
        config = function()
          vim.g.alpha_got = require('delta').hit ~= nil
        end,
      },
      { H.src('delta.nvim'), cmd = 'DeltaGo', deps = { 'alpha.nvim' } },
    },
  },
})
local from_init = require('modly').name
local sub = require('modly.sub').name

H.after_startup(function()
  H.eq({ from_init, sub }, { 'modly', 'sub' }, 'require() from init.lua loads it, and its submodules')

  -- After startup, an add() of spec files reads them in its task: a require() meanwhile
  -- cannot wait, and says so; pep.load() is the wait.
  H.write('lua/late_specs/two.lua', { ('return { %q, cmd = "TwoGo" }'):format(H.src('twomods')) })
  pep.add('late_specs')
  local early_ok, early_err = pcall(require, 'two')
  H.eq(early_ok, false, 'require() while add() still reads its files fails')
  H.eq(tostring(early_err):find('still registering your plugins', 1, true) ~= nil, true, 'and says why')
  H.eq(pep.load('twomods'), true, 'pep.load() waits for the add() and the load')
  H.eq(type(require('two')), 'table', 'then require() finds it')
  H.eq(vim.g.modly_runs, 1, 'its module ran once')
  -- A `now` load whose config awaits ends after startup: nothing waits for it.
  H.wait(function()
    return H.plugin('beta.nvim').state == 'loaded'
  end, 'beta, whose config sleeps')
  H.eq(vim.g.beta_twin, true, 'require() inside a config, in a task, loads another plugin')
  H.eq(H.plugin('twin.nvim').reason, 'require twin', 'that one says why')

  local t0 = vim.uv.hrtime()
  pep.load('alpha.nvim')
  H.eq((vim.uv.hrtime() - t0) / 1e6 < 2000, true, 'a require() cycle does not hang')
  H.eq(H.plugin('alpha.nvim').state, 'failed', 'the config whose require() closed the cycle fails')
  H.eq(H.noted('waits for this very require'), true, 'and says why')
end)
