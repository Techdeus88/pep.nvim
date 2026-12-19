-- # numbers the rows of Plugins, Triggers and Logs: the last number is the count the view
-- gives, whatever is open, and nothing else changes.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

pep.setup({
  confirm = false,
  addons = { ui = true, messages = true },
  specs = {
    {
      { H.src('alpha.nvim'), load = 'now' },
      { H.src('beta.nvim'), load = 'later' },
      { H.src('gamma'), event = { 'User A', 'User B' }, cmd = 'GammaGo' },
      { H.src('vimmy'), event = 'User A' },
      { H.src('opy'), ft = 'zig' },
      { H.src('cargo'), cmd = 'CargoGo', cond = false },
    },
  },
})

---@return string[]
local function lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end
--- The numbers shown, top to bottom.
---@return integer[]
local function numbers()
  local res = {}
  for _, line in ipairs(lines()) do
    res[#res + 1] = tonumber(line:match('^%s+(%d+) '))
  end
  return res
end
---@param n integer
---@return integer[]
local function upto(n)
  return vim.fn.range(1, n)
end
---@param text string
local function go(text)
  for i, line in ipairs(lines()) do
    if line:find(text, 1, true) then
      vim.api.nvim_win_set_cursor(0, { i, 0 })
      return vim.api.nvim_exec_autocmds('CursorMoved', { buffer = 0 })
    end
  end
  error(('no `%s` in\n%s'):format(text, table.concat(lines(), '\n')))
end
--- The count on a view's tab.
---@param view string
---@return integer?
local function on_tab(view)
  return tonumber(vim.wo.winbar:match(view .. ' (%d+)'))
end

H.after_startup(function()
  H.wait(function()
    return H.plugin('beta.nvim').state == 'loaded'
  end, 'startup')
  vim.o.columns, vim.o.lines = 110, 60
  pep.open()
  local plain = lines()
  H.eq(numbers(), {}, 'none at first')

  -- Plugins.
  H.press('#')
  H.eq(numbers(), upto(6), 'a number for each')
  H.eq(numbers()[6], on_tab('Plugins'), 'as many as its tab says')
  for _, line in ipairs(lines()) do
    H.eq(vim.api.nvim_strwidth(line) <= 110, true, 'it fits: ' .. line)
  end
  go('alpha.nvim')
  H.press('<CR>')
  H.eq(numbers(), upto(6), 'its details have none')
  H.press('<CR>')
  H.press('ll')
  H.eq(numbers(), upto(3), 'from 1 in each filter: Waiting')
  H.press('hh')

  -- Triggers: each group by itself, and what is behind one.
  H.press('<Tab>')
  -- Events A and B, the filetype, the command, then now and later.
  H.eq(numbers(), { 1, 2, 1, 1, 1, 2 }, 'each group')
  H.eq(on_tab('Triggers'), 4, 'its tab: all but the Schedule')
  go('User A')
  H.press('<CR>')
  H.eq(numbers(), { 1, 1, 2, 2, 1, 1, 1, 2 }, 'the two plugins behind one')
  H.press('<CR>')

  -- Profile has none.
  H.press('<Tab>')
  local profile = lines()
  H.press('#')
  H.eq(lines(), profile, 'nothing to number')

  -- Logs: each message, however many lines it has.
  H.press('<Tab>')
  require('pep.events').report('one\ntwo\nthree')
  H.wait(function()
    return lines()[#lines()]:find('three', 1, true) ~= nil
  end, 'the message')
  H.eq(numbers(), upto(on_tab('Logs')), 'a number for each message')
  H.eq(lines()[#lines() - 2]:match('^%s+(%d+) '), tostring(on_tab('Logs')), 'on its first line')

  -- And off again.
  H.press('#')
  H.eq(numbers(), {}, 'none')
  H.press('<Tab>')
  H.eq(lines(), plain, 'as it was')

  -- The ui's `numbers` option: how it opens, each time; # goes on from there.
  ---@param value any
  local function reopen(value)
    pep.addon('ui', { numbers = value })
    pep.open()
  end
  reopen(true)
  H.eq(numbers(), upto(6), 'true: numbered as it opens')
  H.press('#')
  H.eq(numbers(), {}, 'and # turns that off')
  local win = vim.api.nvim_get_current_win()
  pep.close()
  H.wait(function()
    return not vim.api.nvim_win_is_valid(win)
  end, 'it to close')
  pep.open()
  H.eq(numbers(), upto(6), 'opened again: numbered')
  reopen(false)
  H.eq(numbers(), {}, 'false: none')
  H.eq(H.noted('ui `numbers`'), false, 'no warning for those')
  reopen('yes')
  H.eq(numbers(), {}, 'anything else: none')
  H.eq(H.noted('ui `numbers` is true or false, not "yes"'), true, 'and it says so')
end)
