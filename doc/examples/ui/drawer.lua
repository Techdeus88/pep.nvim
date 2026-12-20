-- Bottom drawer: your plugins in a split that slides up to half the screen, so you keep
-- your code in view above it. q slides it back down; the other keys are in
-- plugins_view.lua, which it needs beside it.
-- Needs Neovim 0.13. Run: :luafile doc/examples/ui/drawer.lua

local ratio = 0.5 -- how far up the screen it goes

local api = vim.api
local view = dofile(vim.fs.joinpath(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)), 'plugins_view.lua'))

local main = api.nvim_get_current_win()
-- win = -1 splits the whole screen, so it spans every column. Two rows: the winbar needs one.
local win = api.nvim_open_win(view.buf, true, { split = 'below', win = -1, height = 2 })
for name, value in pairs({ signcolumn = 'no', winfixheight = true, winfixbuf = true, winpinned = true }) do
  api.nvim_set_option_value(name, value, { win = win, scope = 'local' })
end

-- A split has no footer, so the keys go at the end of the winbar.
local hints = { '%=' }
for _, hint in ipairs(view.hints) do
  hints[#hints + 1] = ('%%#%s#%s'):format(hint[2], hint[1])
end
view.attach(win, {
  bar_end = table.concat(hints),
  width = function()
    return math.min(110, vim.o.columns)
  end,
})

local function full_height()
  return math.max(2, math.floor((vim.o.lines - vim.o.cmdheight) * ratio))
end

-- The bottom edge stays put and the top edge moves, which is what makes it slide.
local function set_height(rows)
  if not api.nvim_win_is_valid(win) then
    return false
  end
  api.nvim_win_resize(win, -1, math.max(2, rows), { anchor = 'bottom' })
end

local closing = false
view.tween(180, function(t)
  if closing or set_height(math.floor(full_height() * t)) == false then
    return false
  end
  view.top()
end)

local function close()
  if closing then
    return
  end
  closing = true
  -- Back to where you were, or to a new window if the drawer is all that is left.
  if not api.nvim_win_is_valid(main) then
    main = api.nvim_open_win(api.nvim_create_buf(true, false), false, { split = 'above', win = win })
  end
  api.nvim_set_current_win(main)
  local from = api.nvim_win_get_height(win)
  view.tween(140, function(t)
    return set_height(math.floor(from * (1 - t)))
  end, function()
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
  end)
end
vim.keymap.set('n', 'q', close, { buf = view.buf, nowait = true })

-- Stay at half when the terminal changes size.
api.nvim_create_autocmd('VimResized', {
  callback = function()
    if not api.nvim_win_is_valid(win) then
      return true -- removes this autocmd
    end
    if not closing then
      set_height(full_height())
      view.refresh()
    end
  end,
})
