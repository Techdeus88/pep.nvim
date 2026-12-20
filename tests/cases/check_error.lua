-- A check nobody awaits says when it fails, from the main loop: an error can come up in a
-- fast callback, where whoever shows the report may call next to nothing of Neovim's API.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, async, events = require('pep'), require('pep.async'), require('pep.events')

pep.setup({ confirm = false, specs = { { { H.src('gamma'), cmd = 'GammaGo' } } } })

H.after_startup(function()
  local reports = {}
  events.on('Report', function(d)
    reports[#reports + 1] = { d.msg, d.level, vim.in_fast_event() }
  end, { priority = 0 })

  local was_fast
  ---@async
  ---@diagnostic disable-next-line: duplicate-set-field
  async.read = function()
    async.await(function(done)
      vim.uv.fs_stat(H.root, function()
        done()
      end)
    end)
    was_fast = vim.in_fast_event()
    error('read boom', 0)
  end
  pep.check()
  H.wait(function()
    return #reports > 0
  end, 'the error to be reported')
  H.eq(was_fast, true, 'it came up in a fast callback')
  H.eq(reports, { { 'check: read boom', vim.log.levels.ERROR, false } }, 'and is told once, out of it')
end)
