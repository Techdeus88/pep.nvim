-- Two builds run at once, the third waits for a slot; and closing a command run as a
-- process group kills what it started too, not only its leader.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local async = require('pep.async')
local events = require('pep.events')

local dir = vim.fs.joinpath(H.home, 'running')
local seen = vim.fs.joinpath(H.home, 'seen')
vim.fn.mkdir(dir, 'p')
-- Each build counts the builds running as it starts, and runs long enough to overlap.
local function build(name)
  return ('touch %s/%s; ls %s | wc -l >> %s; sleep 0.4; rm %s/%s'):format(dir, name, dir, seen, dir, name)
end

local built = 0
events.on('Build', function()
  built = built + 1
end)

pep.setup({
  confirm = false,
  specs = {
    {
      { H.src('gamma'), cmd = 'GammaGo', build = build('gamma') },
      { H.src('cmdy'), cmd = 'CmdyGo', build = build('cmdy') },
      { H.src('twomods'), cmd = 'TwoGo', build = build('twomods') },
    },
  },
})

--- Whether a process is still running: not gone, and not a zombie waiting to be reaped.
---@param pid integer
---@return boolean
local function alive(pid)
  local stat = vim.trim(vim.fn.system({ 'ps', '-o', 'stat=', '-p', tostring(pid) }))
  return stat ~= '' and not stat:find('Z')
end

H.after_startup(function()
  H.wait(function()
    return built == 3
  end, 'the three builds', 5000)
  local counts = {}
  for line in io.lines(seen) do
    counts[#counts + 1] = tonumber(vim.trim(line))
  end
  table.sort(counts)
  H.eq(#counts, 3, 'each build counted')
  H.eq(counts[3], 2, 'two ran together, never three')

  local pidfile = vim.fs.joinpath(H.home, 'child')
  local task = async.spawn(
    'group',
    ---@async
    function()
      return async.system({ 'sh', '-c', ('sleep 61 & echo $! > %s; wait'):format(pidfile) }, { group = true })
    end
  )
  H.wait(function()
    local f = io.open(pidfile)
    local text = f and f:read('*a') or ''
    if f then
      f:close()
    end
    return text:match('%d') ~= nil
  end, 'the command to start its child')
  local child = assert(tonumber(vim.trim(io.lines(pidfile)())))
  task:close()
  H.wait(function()
    return not alive(child)
  end, 'the child to be killed with its group')
end)
