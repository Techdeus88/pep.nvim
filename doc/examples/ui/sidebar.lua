-- Sidebar tree: a real split that slides open and survives :only.
-- <CR>, l or a double click opens, R refreshes, q closes.
-- Needs Neovim 0.13. Run: :luafile doc/examples/ui/sidebar.lua

local function tween(ms, on_frame, on_done)
  local start = vim.uv.hrtime()
  ---@async
  local function run()
    while true do
      local t = math.min((vim.uv.hrtime() - start) / 1e6 / ms, 1)
      -- Ease-out cubic. Returning false stops it, e.g. when the window is gone.
      if on_frame(1 - (1 - t) ^ 3) == false then
        return
      end
      if t == 1 then
        break
      end
      vim.async.sleep(16)
    end
    if on_done then
      on_done()
    end
  end
  return vim.async.run(run)
end

local api = vim.api
local ns = api.nvim_create_namespace('demo.sidebar')
local root, open, nodes = vim.fn.getcwd(), {}, {}
local buf = api.nvim_create_buf(false, true)
vim.bo[buf].bufhidden = 'wipe'
vim.bo[buf].filetype = 'demo-tree'

local function walk(dir, depth)
  local entries = {}
  for name, kind in vim.fs.dir(dir) do
    entries[#entries + 1] = { name = name, dir = kind == 'directory', depth = depth, path = vim.fs.joinpath(dir, name) }
  end
  table.sort(entries, function(a, b)
    if a.dir ~= b.dir then
      return a.dir
    end
    return a.name < b.name
  end)
  for _, e in ipairs(entries) do
    nodes[#nodes + 1] = e
    if open[e.path] then
      walk(e.path, depth + 1)
    end
  end
end

local function render()
  nodes = {}
  walk(root, 0)
  local lines = vim.tbl_map(function(n)
    local icon = not n.dir and ' ' or open[n.path] and '▾' or '▸'
    return ('%s%s %s'):format(('  '):rep(n.depth), icon, n.name)
  end, nodes)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  for i, n in ipairs(nodes) do
    if n.dir then
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = #lines[i], hl_group = 'Directory' })
    else
      local size = (vim.uv.fs_stat(n.path) or { size = 0 }).size
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, {
        virt_text = { { ('%.1fk'):format(size / 1024), 'Comment' } },
        virt_text_pos = 'eol_right_align',
      })
    end
  end
end

local main = api.nvim_get_current_win()
local win = api.nvim_open_win(buf, true, { split = 'left', win = -1, width = 1 })
for name, value in pairs({
  number = false,
  relativenumber = false,
  signcolumn = 'no',
  wrap = false,
  cursorline = true,
  winfixwidth = true,
  winfixbuf = true,
  winpinned = true,
  winbar = '%#Title# ' .. vim.fs.basename(root) .. '%=%#Comment#q close ',
}) do
  api.nvim_set_option_value(name, value, { win = win, scope = 'local' })
end
render()
tween(150, function(t)
  if not api.nvim_win_is_valid(win) then
    return false
  end
  api.nvim_win_resize(win, math.max(1, math.floor(32 * t)), -1, { anchor = 'left' })
end)

local function activate()
  local n = nodes[api.nvim_win_get_cursor(win)[1]]
  if n.dir then
    open[n.path] = not open[n.path] or nil
    render()
  else
    if not api.nvim_win_is_valid(main) then
      main = api.nvim_open_win(api.nvim_create_buf(true, false), false, { split = 'right', win = win })
      api.nvim_win_resize(win, 32, -1)
    end
    api.nvim_set_current_win(main)
    vim.cmd.edit(vim.fn.fnameescape(n.path))
  end
end
for _, lhs in ipairs({ '<CR>', 'l', '<2-LeftMouse>' }) do
  vim.keymap.set('n', lhs, activate, { buf = buf, nowait = true })
end
vim.keymap.set('n', 'R', render, { buf = buf, nowait = true })
vim.keymap.set('n', 'q', function()
  api.nvim_win_close(win, true)
end, { buf = buf, nowait = true })
