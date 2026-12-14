-- `build` as a list runs each in order and stops at the first that fails; a `build` pep
-- cannot run is reported once, at the spec, and dropped. A `:Cmd` build of a plugin `cond`
-- turned off has not failed: it waits, and runs once pep.enable() turns the plugin on.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

local built = {}
events.on('Build', function(d)
  built[d.plugin.name] = d
end)

pep.setup({
  confirm = false,
  specs = {
    {
      H.src('gamma'),
      cmd = 'GammaGo',
      build = {
        'echo one > made1',
        function(p)
          vim.fn.writefile({ 'two' }, p.path .. '/made2')
        end,
        'echo three > made3',
      },
    },
    { H.src('beta.nvim'), cmd = 'BetaGo', build = { 'exit 2', 'echo x > never' } },
    { H.src('twomods'), cmd = 'TwoGo', build = { 'make', 42 } },
    { H.src('alpha.nvim'), cmd = 'AlphaCmd', cond = false, build = ':AlphaCmd built' },
  },
})

H.after_startup(function()
  H.wait(function()
    return built.gamma ~= nil and built['beta.nvim'] ~= nil
  end, 'the builds', 10000)

  local g = H.plugin('gamma')
  H.eq(built.gamma.ok, true, 'the list built')
  for i, want in ipairs({ 'one', 'two', 'three' }) do
    H.eq(vim.fn.readfile(g.path .. '/made' .. i), { want }, 'step ' .. i)
  end

  local b = H.plugin('beta.nvim')
  H.eq(built['beta.nvim'].ok, false, 'a failing step fails the build')
  H.eq(vim.uv.fs_stat(b.path .. '/never'), nil, 'and the steps after it never run')

  H.eq(H.noted('`twomods` `build` takes a command, a function or a list of them'), true, 'a bad build is reported')
  H.eq({ H.plugin('twomods').data.build, built.twomods }, { nil, nil }, 'and dropped')

  local a = H.plugin('alpha.nvim')
  H.wait(function()
    return a.task and a.task.build and a.task.build:completed()
  end, "the off plugin's build to end")
  H.eq(H.noted('build of `alpha.nvim` failed'), false, 'an off plugin has not failed its build')
  H.eq({ built['alpha.nvim'], a.activity }, { nil, nil }, 'nor is it building')
  H.eq(require('pep.build').interrupted(a), true, 'its build waits for it')

  H.wait(function()
    return pep.enable('alpha.nvim'):completed()
  end, 'enable()')
  H.wait(function()
    return built['alpha.nvim'] ~= nil
  end, 'the build once it is on', 10000)
  H.eq({ built['alpha.nvim'].ok, vim.g.alpha_cmd and vim.g.alpha_cmd.args }, { true, 'built' }, 'it ran')
  H.eq(require('pep.build').interrupted(a), false, 'and is done')
end)
