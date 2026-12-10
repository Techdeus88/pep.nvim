-- phases: 2
-- A build cut off by quitting leaves its marker: the next start runs it again, once the
-- UI is up, and a load of the plugin waits for it meanwhile.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local disk = require('pep.disk')

local marker = vim.fs.joinpath(disk.dir, 'gamma', '.git', 'pep-build')
if H.phase == 2 then
  local f = assert(io.open(marker, 'w'))
  f:close()
end
vim.g.runs = 0
pep.setup({
  confirm = false,
  specs = { { { H.src('gamma'), load = 'now', build = 'echo again' } } },
})
H.ready()
local at_setup = { state = H.plugin('gamma').state, activity = H.plugin('gamma').activity }

H.after_startup(function()
  local gamma = H.plugin('gamma')
  H.wait(function()
    return gamma.activity == nil and gamma.state == 'loaded'
  end, 'the build and the load')
  if H.phase == 1 then
    H.eq(gamma.build_log, { 'again' }, 'built once installed')
    return
  end
  H.eq(at_setup, { state = 'pending', activity = 'building' }, 'the rerun holds the now load back, not init.lua')
  H.eq(gamma.build_log, { 'again' }, 'and ran again')
  H.eq(vim.uv.fs_stat(marker), nil, 'its marker is gone')
end)
