-- With debug on, the Logs view has pep's debug lines too, among the messages in the order
-- they happened, and a new one shows while it is open. With debug off, only the messages.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local log = require('pep.log')

pep.setup({
  confirm = false,
  debug = true,
  addons = { ui = true, messages = true },
  specs = {
    {
      { H.src('alpha.nvim'), load = 'now' },
      { H.src('beta.nvim'), lazy = true },
    },
  },
})

---@return string[]
local function lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end
--- The number of the first line with `text`.
---@param text string plain
---@return integer?
local function at(text)
  for i, line in ipairs(lines()) do
    if line:find(text, 1, true) then
      return i
    end
  end
end

H.after_startup(function()
  vim.o.columns, vim.o.lines = 120, 60
  pep.open()
  H.press('<S-Tab>')
  H.wait(function()
    return at('loaded alpha.nvim by now') ~= nil
  end, 'Logs: the steps')

  -- The debug lines, with the part of pep they come from.
  for _, want in ipairs({ 'setup() from', 'alpha.nvim: packadd', 'Load alpha.nvim (now)' }) do
    H.eq(at(want) ~= nil, true, 'debug line: ' .. want)
  end
  H.eq(lines()[at('alpha.nvim: packadd')]:find('· loader', 1, true) ~= nil, true, 'tagged with its part of pep')

  -- In the order they happened: the event's line, then what the messages add-on made of it.
  H.eq(at('setup() from') < at('Load alpha.nvim (now)'), true, 'setup first')
  H.eq(at('Load alpha.nvim (now)') < at('loaded alpha.nvim by now'), true, 'the event before its message')

  -- The count is every line, messages and debug lines.
  local view = require('pep.addons.ui.logs')
  H.eq(view.count(), #pep.messages() + log.debug_count(), 'counted')

  -- A new debug line shows while the view is open, and is followed.
  log.debug('test', 'a new debug line')
  H.wait(function()
    return lines()[#lines()]:find('a new debug line$') ~= nil
  end, 'a new debug line, followed')

  -- With debug off, only the messages.
  log.debug_on = false
  require('pep.events').report('without debug')
  H.wait(function()
    return at('without debug') ~= nil
  end, 'a report')
  H.eq({ at('setup() from'), at('a new debug line') }, { nil, nil }, 'no debug lines')
  H.eq(view.count(), #pep.messages(), 'counted without them')
end)
