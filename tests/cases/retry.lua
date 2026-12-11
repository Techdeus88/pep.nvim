-- async.retry tries again only while `again` says the result may pass, waiting twice as
-- long each time, and never retries an error. git.fetch retries what the network failed,
-- never what the repo did.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local async = require('pep.async')
local git = require('pep.git')

pep.setup({ confirm = false, specs = {} })

local function always()
  return true
end

H.after_startup(function()
  local calls = 0
  local r = H.task(
    ---@async
    function()
      return async.retry({
        tries = 5,
        delay = 1,
        again = function(n)
          return n < 3
        end,
      }, function()
        calls = calls + 1
        return calls
      end)
    end
  )
  H.eq({ r, calls }, { 3, 3 }, 'tries again until it passes')

  calls = 0
  r = H.task(
    ---@async
    function()
      return async.retry({ tries = 2, delay = 1, again = always }, function()
        calls = calls + 1
        return 'failed ' .. calls
      end)
    end
  )
  H.eq({ r, calls }, { 'failed 2', 2 }, 'at most `tries` times, returning the last')

  calls = 0
  local ok, err = pcall(
    H.task,
    ---@async
    function()
      return async.retry({ tries = 3, delay = 1, again = always }, function()
        calls = calls + 1
        error('boom', 0)
      end)
    end
  )
  H.eq({ ok, tostring(err):find('boom') ~= nil, calls }, { false, true, 1 }, 'an error is never retried')

  local t0 = vim.uv.hrtime()
  H.task(
    ---@async
    function()
      return async.retry({ tries = 3, delay = 50, again = always }, function() end)
    end
  )
  local ms = (vim.uv.hrtime() - t0) / 1e6
  H.eq(ms >= 150 and ms < 2000, true, 'waits 50ms, then 100ms')

  calls = 0
  local t = async.spawn(
    'retry',
    ---@async
    function()
      return async.retry({ tries = 3, delay = 5000, again = always }, function()
        calls = calls + 1
      end)
    end
  )
  vim.wait(50)
  t:close()
  H.wait(function()
    return t:completed()
  end, 'the closed retry to end', 1000)
  H.eq(calls, 1, 'closing it while it waits stops it')

  H.eq(
    git.transient({ code = 128, signal = 0, stderr = 'fatal: unable to access: Could not resolve host: github.com' }),
    true,
    'no DNS is the network'
  )
  H.eq(git.transient({ code = 124, signal = 15, stderr = '' }), true, 'so is a timeout')
  H.eq(
    git.transient({ code = 128, signal = 0, stderr = "fatal: repository 'https://x/y' not found" }),
    false,
    'a missing repo is not'
  )
  H.eq(git.transient({ code = 0, signal = 0, stderr = 'connection reset' }), false, 'a success never is')

  local run, tries = git.run, 0
  git.fetch_retry.delay = 1
  ---@diagnostic disable-next-line: duplicate-set-field
  git.run = function()
    tries = tries + 1
    if tries < 3 then
      return { code = 128, signal = 0, stdout = '', stderr = 'fatal: unable to access: Connection reset by peer' }
    end
    return { code = 0, signal = 0, stdout = '', stderr = '' }
  end
  H.eq(
    H.task(
      ---@async
      function()
        return git.fetch(H.home)
      end
    ).code,
    0,
    'a fetch the network failed passes on its third try'
  )
  H.eq(tries, 3, 'three tries')

  tries = 0
  ---@diagnostic disable-next-line: duplicate-set-field
  git.run = function()
    tries = tries + 1
    return { code = 128, signal = 0, stdout = '', stderr = "fatal: repository 'x' not found" }
  end
  H.eq(
    H.task(
      ---@async
      function()
        return git.fetch(H.home)
      end
    ).code,
    128,
    'one the repo failed fails'
  )
  H.eq(tries, 1, 'at once')
  git.run = run
end)
