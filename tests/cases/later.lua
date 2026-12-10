-- The later queue is one task: it works M.budget ms at a time and lets the editor run
-- between, then emits Later once.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

local ran, between, later_events = 0, nil, 0
events.on('Later', function()
  later_events = later_events + 1
end)
pep.setup({ confirm = false, specs = { { { H.src('beta.nvim') } } } })
for _ = 1, 20 do
  pep.later(function()
    if ran == 0 then
      vim.schedule(function()
        between = ran
      end)
    end
    ran = ran + 1
    local t = vim.uv.hrtime()
    while (vim.uv.hrtime() - t) / 1e6 < 2 do
    end
  end)
end

H.after_startup(function()
  H.wait(function()
    return later_events > 0
  end, 'Later')
  H.eq(ran, 20, 'every later function ran')
  H.eq(between ~= nil and between < 20, true, 'the editor ran between them')
  H.eq(H.plugin('beta.nvim').state, 'loaded', 'with the later plugin')
  pep.later(function()
    vim.g.late_later = true
  end)
  H.wait(function()
    return vim.g.late_later == true
  end, 'a later() after the queue drained')
  H.eq(later_events, 1, 'Later fires once')
end)
