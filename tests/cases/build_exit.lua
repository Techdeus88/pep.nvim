-- phases: 2
-- Quitting while a shell build runs kills it and all it started (here a sleep in the
-- background, as make starts cargo); its marker stays, so the next start runs it again.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

local pidfile = vim.fs.joinpath(H.home, 'child')
pep.setup({
  confirm = false,
  specs = {
    {
      {
        H.src('gamma'),
        cmd = 'GammaGo',
        build = H.phase == 1 and ('sleep 61 & echo $! > %s; wait'):format(pidfile) or 'echo again',
      },
    },
  },
})

H.after_startup(function()
  if H.phase == 1 then
    H.wait(function()
      local f = io.open(pidfile)
      local text = f and f:read('*a') or ''
      if f then
        f:close()
      end
      return text:match('%d') ~= nil
    end, 'the build to start its child')
    H.eq(H.plugin('gamma').activity, 'building', 'still building as Neovim quits')
    return
  end
  local child = assert(tonumber(vim.trim(io.lines(pidfile)())))
  local stat = vim.trim(vim.fn.system({ 'ps', '-o', 'stat=', '-p', tostring(child) }))
  if stat ~= '' and not stat:find('Z') then
    vim.uv.kill(child, 'sigkill')
  end
  H.eq(stat == '' or stat:find('Z') ~= nil, true, 'quitting killed what the build started')
  local gamma = H.plugin('gamma')
  H.wait(function()
    return gamma.activity == nil
  end, 'the rerun')
  H.eq(gamma.build_log, { 'again' }, 'and the next start ran it again')
end)
