-- `gf` in the Plugins view: to where a plugin's own spec is written, in the window you came
-- from, and the drawer closes. Not to a comment, nor to another that only depends on it.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local api = vim.api

local function q(name)
  return ('%q'):format(H.src(name))
end
H.write('lua/goto_specs/a.lua', {
  '-- { ' .. q('alpha.nvim') .. ' }',
  'return {',
  '  { ' .. q('beta.nvim') .. ", cmd = 'B', deps = { " .. q('alpha.nvim') .. ', ' .. q('cmdy') .. ' } },',
  '  {',
  '    ' .. q('alpha.nvim') .. ',',
  "    cmd = 'A',",
  '  },',
  '}',
})
H.write('lua/goto_specs/b.lua', { '', 'return ' .. q('gamma') })

pep.setup({
  confirm = false,
  addons = { ui = true },
  specs = {
    'goto_specs',
    { { H.src('vimmy'), cmd = 'V' }, { H.src('opy'), cmd = 'O' } },
  },
})

--- Open the drawer, with the cursor on a plugin's row.
---@param name string
---@return integer win
local function on(name)
  pep.open()
  local win = api.nvim_get_current_win()
  H.wait(function()
    for i, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
      if H.row_name(line) == name then
        api.nvim_win_set_cursor(win, { i, 0 })
        return true
      end
    end
    return false
  end, name)
  return win
end

--- Where `gf` on a plugin goes: the file, and the text from the cursor on.
---@param name string
---@param keys? string
---@return string file, string text, integer line
local function go(name, keys)
  local win = on(name)
  H.press(keys or 'gf')
  H.wait(function()
    return not api.nvim_win_is_valid(win)
  end, 'the drawer to close')
  local at = api.nvim_win_get_cursor(0)
  return vim.fs.basename(api.nvim_buf_get_name(0)), api.nvim_get_current_line():sub(at[2] + 1), at[1]
end

H.after_startup(function()
  vim.o.columns, vim.o.lines = 120, 40
  local main = api.nvim_get_current_win()

  local file, text, line = go('alpha.nvim')
  H.eq({ file, line, text }, { 'a.lua', 5, q('alpha.nvim') .. ',' }, 'its own spec')
  H.eq(api.nvim_get_current_win(), main, 'in the window you came from')
  H.eq(vim.bo.filetype, 'lua', 'a file opened as any')

  file, text, line = go('cmdy')
  H.eq({ file, line, text:sub(1, #q('cmdy')) }, { 'a.lua', 3, q('cmdy') }, 'a dependency: where it is named')
  file, text, line = go('gamma')
  H.eq({ file, line, text }, { 'b.lua', 2, q('gamma') }, 'a file that is one string')
  file, text = go('opy')
  H.eq({ file, text:sub(1, 5) }, { 'ui_goto.lua', "'opy'" }, 'a source made by a function: its name')
  file, text = go('vimmy', '<CR>jgf')
  H.eq({ file, text:sub(1, 7) }, { 'ui_goto.lua', "'vimmy'" }, 'from its details')

  -- As it is now, not as it was read.
  go('gamma')
  api.nvim_buf_set_lines(0, 0, 0, false, { '', '' })
  H.eq(select(3, go('gamma')), 4, 'in a buffer you changed')
  vim.cmd('silent! undo')

  -- A window that has the file, and one that keeps its buffer.
  vim.cmd.vsplit()
  local right = api.nvim_get_current_win()
  vim.cmd.enew()
  go('gamma')
  H.eq(api.nvim_get_current_win() ~= right, true, 'where the file shows already')
  api.nvim_set_current_win(right)
  vim.wo.winfixbuf = true
  local buf = api.nvim_get_current_buf()
  H.eq((go('alpha.nvim')), 'a.lua', "with 'winfixbuf'")
  H.eq(api.nvim_win_get_buf(right), buf, 'that window keeps its buffer')

  -- Nowhere to go: it says so, and stays. So do the other views, and the line on top.
  vim.cmd.only({ bang = true })
  H.plugin('gamma').origin = { file = '/nowhere/x.lua' }
  local win = on('gamma')
  H.press('gf')
  H.eq(api.nvim_get_current_win(), win, 'no file: the drawer stays')
  H.eq(H.noted('`gamma`: there is no file with its spec'), true, 'and it says so')
  H.press('<Tab>gf')
  H.eq(api.nvim_get_current_win(), win, 'nothing in another view')
end)
