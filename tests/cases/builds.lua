-- Builds are the plugin's own tasks, and a load that needs one awaits it: a shell build
-- streaming its output, a Lua build that awaits, the function(p, done) form, its
-- timeout, a failing build, and a load that waits for a build two levels down.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

local built = {}
events.on('Build', function(d)
  built[d.plugin.name] = d
end)
local waited = {}
events.on('LoadWait', function(d)
  waited[#waited + 1] = d.plugin.name .. '<' .. d.build.name
end)

pep.setup({
  confirm = false,
  build_timeout = 1,
  specs = {
    {
      -- alpha needs beta, which needs gamma, whose build is slow.
      { H.src('alpha.nvim'), cmd = 'AlphaCmd', deps = { 'beta.nvim' } },
      { H.src('beta.nvim'), cmd = 'BetaGo', deps = { 'gamma' } },
      { H.src('gamma'), cmd = 'GammaGo', build = 'echo one; sleep 0.4; echo two' },
      {
        H.src('builder'),
        cmd = 'BuilderGo',
        ---@async
        build = function()
          vim.async.sleep(50)
          require('builder').make()
        end,
      },
      {
        H.src('cmdy'),
        cmd = 'CmdyGo',
        build = function(_, done)
          vim.defer_fn(function()
            vim.g.cmdy_done = true
            done()
          end, 50)
        end,
      },
      -- A callback build that never calls done().
      {
        H.src('twomods'),
        cmd = 'TwoGo',
        build = function(_, _)
          -- Nobody keeps done(): the wait for it must outlive a collection.
          vim.defer_fn(function()
            collectgarbage()
            collectgarbage()
          end, 100)
        end,
      },
      { H.src('broken.nvim'), cmd = 'BrokenGo', build = 'echo nope >&2; exit 3' },
    },
  },
})

H.after_startup(function()
  local alpha, beta, gamma = H.plugin('alpha.nvim'), H.plugin('beta.nvim'), H.plugin('gamma')
  H.eq(gamma.activity, 'building', 'gamma builds in the background')
  vim.cmd('AlphaCmd go')
  H.eq(alpha.state, 'pending', 'alpha waits for a build two levels down, without blocking')
  H.eq(vim.g.alpha_cmd, nil, 'and so does its command')
  H.wait(function()
    return vim.g.alpha_cmd ~= nil
  end, 'the command once the build ends')
  H.eq({ gamma.state, beta.state, alpha.state }, { 'loaded', 'loaded', 'loaded' }, 'all loaded after it')
  H.eq(gamma.order < beta.order and beta.order < alpha.order, true, 'deepest first')
  H.eq(waited, { 'alpha.nvim<gamma' }, 'it said what it waited for, once')
  H.eq(gamma.build_log, { 'one', 'two' }, 'the shell build streamed its output')
  H.eq(built.gamma.ok, true, 'and ended well')

  H.wait(function()
    return built.builder ~= nil and built.cmdy ~= nil
  end, 'the Lua builds')
  H.eq(vim.g.builder_made, true, 'a Lua build awaited, then required its own module')
  H.eq(vim.g.builder_plugin, nil, 'without loading the plugin')
  H.eq(H.plugin('builder').state, 'pending', 'which still waits for its trigger')
  H.eq(package.loaded.builder, nil, 'and the module it loaded is forgotten')
  H.eq({ vim.g.cmdy_done, built.cmdy.ok }, { true, true }, 'a function(p, done) build ends with done()')

  H.wait(function()
    return built.twomods ~= nil
  end, 'the callback build to time out', 3000)
  H.eq(built.twomods.err, 'did not call done() within 1s', 'it fails after build_timeout')
  H.wait(function()
    return built['broken.nvim'] ~= nil
  end, 'the failing build')
  H.eq(built['broken.nvim'].err, 'nope', 'a failing build says what it printed')
  local marker = vim.fs.joinpath(H.plugin('broken.nvim').path, '.git', 'pep-build')
  H.eq(vim.uv.fs_stat(marker), nil, 'and keeps no marker, so it does not rerun')
end)
