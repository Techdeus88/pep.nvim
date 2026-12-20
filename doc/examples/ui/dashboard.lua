-- Modal dashboard: a centered float over a dimmed backdrop, showing your plugins.
-- q or <Esc> closes it; the other keys are in plugins_view.lua, which it needs beside it.
-- Needs Neovim 0.13. Run: :luafile doc/examples/ui/dashboard.lua

local api = vim.api
local view = dofile(vim.fs.joinpath(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)), 'plugins_view.lua'))

--- Where the window goes, at `scale` of its full size.
local function box(scale)
  local w = math.max(1, math.floor(math.min(96, vim.o.columns - 4) * scale))
  local h = math.max(2, math.floor(math.min(28, vim.o.lines - 6) * scale))
  local row, col = math.floor((vim.o.lines - h) / 2) - 1, math.floor((vim.o.columns - w) / 2)
  return { relative = 'editor', width = w, height = h, row = row, col = col }
end

api.nvim_set_hl(0, 'DemoBackdrop', { bg = '#000000' })
local dim = api.nvim_create_buf(false, true)
vim.bo[dim].bufhidden = 'wipe'
local backdrop = api.nvim_open_win(dim, false, {
  relative = 'editor',
  row = 0,
  col = 0,
  width = vim.o.columns,
  height = vim.o.lines,
  style = 'minimal',
  border = 'none',
  focusable = false,
  zindex = 40,
})
vim.wo[backdrop].winhighlight = 'Normal:DemoBackdrop,NormalFloat:DemoBackdrop'
vim.wo[backdrop].winblend = 60

local win = api.nvim_open_win(
  view.buf,
  true,
  vim.tbl_extend('force', box(0.1), {
    style = 'minimal',
    border = 'rounded',
    zindex = 50,
    title = { { ' pep ', 'Title' } },
    title_pos = 'center',
    footer = view.hints,
    footer_pos = 'center',
  })
)
view.attach(win, {
  width = function()
    return box(1).width
  end,
})
view.tween(140, function(t)
  if not api.nvim_win_is_valid(win) then
    return false
  end
  api.nvim_win_set_config(win, box(0.1 + 0.9 * t))
  view.top()
end)

for _, lhs in ipairs({ 'q', '<Esc>' }) do
  vim.keymap.set('n', lhs, function()
    api.nvim_win_close(win, true)
  end, { buf = view.buf, nowait = true })
end

local group = api.nvim_create_augroup('demo.dashboard', {})
api.nvim_create_autocmd('VimResized', {
  group = group,
  callback = function()
    api.nvim_win_set_config(win, box(1))
    api.nvim_win_set_config(backdrop, { width = vim.o.columns, height = vim.o.lines })
    view.refresh()
  end,
})
api.nvim_create_autocmd('WinClosed', {
  group = group,
  pattern = tostring(win),
  callback = function()
    api.nvim_del_augroup_by_id(group)
    pcall(api.nvim_win_close, backdrop, true)
  end,
})
