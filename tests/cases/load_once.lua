-- Plugins are futures: two triggers while a load is under way (its config awaits) share
-- that one load, config runs once, and each trigger replays once the load is done.
-- Closing a task that awaits the load does not stop it.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

vim.g.configs = 0
pep.setup({
  confirm = false,
  specs = {
    {
      {
        H.src('alpha.nvim'),
        cmd = 'AlphaCmd',
        event = 'User GoAlpha',
        ---@async
        config = function()
          vim.async.sleep(80)
          vim.g.configs = vim.g.configs + 1
        end,
      },
      {
        H.src('beta.nvim'),
        cmd = 'BetaGo',
        ---@async
        config = function()
          vim.async.sleep(80)
          vim.g.beta_configured = true
        end,
      },
    },
  },
})

H.after_startup(function()
  local alpha = H.plugin('alpha.nvim')
  vim.api.nvim_exec_autocmds('User', { pattern = 'GoAlpha' })
  H.eq(alpha.state, 'loading', 'the event started the load, and its config awaits')
  local first = alpha.task.load
  -- A second trigger while the first load awaits in its config: the stub is gone already
  -- (disarmed before packadd), so ask the way every trigger asks.
  local second = require('pep.handler').fire(alpha, 'again')
  H.eq(second, first, 'a second trigger gets the load under way, not a new one')
  H.wait(function()
    return alpha.state == 'loaded'
  end, 'the load')
  H.eq(vim.g.configs, 1, 'config ran once for both triggers')
  H.eq(alpha.reason, 'event User GoAlpha', 'the first trigger loaded it')
  H.eq(require('pep.loader').load(alpha, 'late'), first, 'once loaded, every caller still gets that one task')
  H.eq(vim.g.configs, 1, 'and nothing runs again')

  local beta = H.plugin('beta.nvim')
  local loader = require('pep.loader')
  local waiter = vim.async.run(
    ---@async
    function()
      return vim.async.await(loader.load(beta, 'test'))
    end
  )
  waiter:close()
  H.wait(function()
    return beta.state == 'loaded'
  end, 'beta to load though its waiter was closed')
  H.eq(vim.g.beta_configured, true, 'its config ran to the end')
end)
