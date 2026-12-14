-- A task nobody awaits says when it fails (async.loud), unless it was closed.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local async = require('pep.async')

require('pep').setup({ confirm = false, specs = {} })

H.after_startup(function()
  async.loud(
    async.spawn('fails later', function()
      async.tick()
      error('lost boom', 0)
    end),
    'doing the thing'
  )
  H.wait(function()
    return H.noted('doing the thing: lost boom')
  end, 'the error of a task nobody awaits')

  local closed = async.loud(
    async.spawn('closed', function()
      async.event('User', { pattern = 'NeverComes' })
    end),
    'closing'
  )
  closed:close()
  H.wait(function()
    return closed:completed()
  end, 'the closed task to end')
  vim.wait(50)
  H.eq(H.noted('closing'), false, 'a closed task is not an error')

  local done = async.loud(async.spawn('ok', function() end), 'fine')
  H.wait(function()
    return done:completed()
  end, 'the task that passes')
  vim.wait(50)
  H.eq(H.noted('fine'), false, 'a task that passed says nothing')
end)
