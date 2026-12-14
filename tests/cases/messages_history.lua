-- The messages add-on keeps the last `history` messages, oldest first, however many came.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

H.unreport()
pep.setup({ confirm = false, specs = {}, addons = { messages = { history = 3, level = vim.log.levels.ERROR } } })

H.after_startup(function()
  for i = 1, 7 do
    events.report('kept ' .. i)
  end
  local function msgs()
    return vim.tbl_map(function(m)
      return m.msg
    end, pep.messages())
  end
  H.wait(function()
    return msgs()[3] == 'kept 7'
  end, 'the last report to be kept')
  H.eq(msgs(), { 'kept 5', 'kept 6', 'kept 7' }, 'the last three, oldest first')
end)
