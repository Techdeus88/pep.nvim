-- The line with the drawer's keys, in a window too narrow to have them on the bar: there
-- once, at the top, and over no plugin. While the drawer slides open, as you scroll, and as
-- windows are resized; whatever 'splitkeep' does to the rows meanwhile.
--
-- WinScrolled comes from Neovim's main loop, which vim.wait() does not run: so this goes
-- step by step, back to that loop in between.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local api = vim.api

local specs = {}
local names = 'alpha.nvim beta.nvim gamma vimmy opy oncy entery cargo cmdy argy'
for name in names:gmatch('%S+') do
  specs[#specs + 1] = { H.src(name), cmd = 'Go' .. name:sub(1, 2) }
end
specs[1] = { H.src('alpha.nvim'), load = 'now' }
pep.setup({ confirm = false, addons = { ui = true }, specs = { specs } })

-- No redraw of the drawer's own sets it right: git never says what the commits are called.
require('pep.git').at = function()
  require('pep.async').sleep(1e6)
end

local co ---@type thread
--- Back to the main loop, with `keys` typed there.
---@param keys? string
local function typed(keys)
  api.nvim_input(keys or '')
  vim.defer_fn(function()
    assert(coroutine.resume(co))
  end, 60)
  coroutine.yield()
end

--- The lines in view that show the keys, counted from the top.
---@return integer[]
local function shown()
  vim.cmd.redraw()
  local win = api.nvim_get_current_win()
  local row, col = unpack(api.nvim_win_get_position(win))
  local found = {}
  for i = 1, api.nvim_win_get_height(win) - 1 do
    local text = ''
    for c = 1, 15 do
      text = text .. vim.fn.screenstring(row + 1 + i, col + c)
    end
    if text:find('<space> select', 1, true) then
      found[#found + 1] = i
    end
  end
  return found
end

local function run()
  vim.o.columns, vim.o.lines = 100, 40
  vim.o.colorcolumn = '80'
  for _, keep in ipairs({ 'cursor', 'screen', 'topline' }) do
    vim.o.splitkeep = keep
    pep.open()
    local win = api.nvim_get_current_win()
    local twice = false
    for _ = 1, 20 do
      typed()
      twice = twice or #shown() > 1
      if api.nvim_win_get_height(win) == 19 then
        break
      end
    end
    typed()
    local function at(what)
      H.eq(shown(), { 1 }, ('splitkeep=%s: the keys, %s'):format(keep, what))
    end
    H.eq(twice, false, keep .. ': never twice while it slides')
    at('open')
    H.eq(vim.fn.line('w0'), 1, keep .. ': from the first line on')
    H.eq(H.row_name(api.nvim_get_current_line()), 'alpha.nvim', keep .. ': the cursor on the first plugin')
    H.eq(vim.wo.colorcolumn, '', "your 'colorcolumn' is not for it")

    -- The window above is resized with it, and is the one WinScrolled names.
    typed('<C-w>6_')
    at('smaller')
    typed('G')
    H.eq(vim.fn.line('w0') > 1, true, 'scrolled')
    at('scrolled')
    typed('<C-w>19_')
    at('larger')
    typed('gg')
    at('back at the top')
    typed('q')
    H.wait(function()
      return not api.nvim_win_is_valid(win)
    end, 'it to close')
  end
end

api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    H.ready()
    vim.schedule(function()
      co = coroutine.create(function()
        local ok, err = xpcall(run, debug.traceback)
        if ok then
          io.stdout:write('pep: case done\n')
          vim.cmd('qa!')
        end
        io.stderr:write(tostring(err) .. '\n')
        vim.cmd('cq')
      end)
      assert(coroutine.resume(co))
    end)
  end,
})
