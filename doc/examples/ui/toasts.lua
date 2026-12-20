-- Toast notifications: stacked floats that slide in and fade out. Replaces vim.notify
-- for this session. No keys: they never take focus and go after 3 seconds.
-- Needs Neovim 0.13. Run: :luafile doc/examples/ui/toasts.lua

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
local styles = {
  [vim.log.levels.ERROR] = { 'Error', 'DiagnosticError' },
  [vim.log.levels.WARN] = { 'Warning', 'DiagnosticWarn' },
  [vim.log.levels.INFO] = { 'Info', 'DiagnosticInfo' },
}
local stack = {}

-- Newest at the bottom; each toast sits on top of the one below it.
local function place()
  stack = vim.tbl_filter(function(t)
    return api.nvim_win_is_valid(t.win)
  end, stack)
  local bottom = vim.o.lines - vim.o.cmdheight - 1
  for i = #stack, 1, -1 do
    local t = stack[i]
    bottom = bottom - t.height - 2
    api.nvim_win_set_config(t.win, { relative = 'editor', row = bottom, col = math.floor(t.col) })
  end
end

local function dismiss(t)
  tween(200, function(k)
    if not api.nvim_win_is_valid(t.win) then
      return false
    end
    vim.wo[t.win].winblend = math.floor(100 * k)
  end, function()
    api.nvim_win_close(t.win, true)
    place()
  end)
end

vim.notify = vim.schedule_wrap(function(msg, level, opts)
  opts = opts or {}
  local style = styles[level] or styles[vim.log.levels.INFO]
  local lines = vim.split(msg, '\n')
  local width = 16
  for _, l in ipairs(lines) do
    width = math.min(48, math.max(width, vim.fn.strdisplaywidth(l) + 1))
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local t = { height = #lines, col = vim.o.columns }
  t.win = api.nvim_open_win(buf, false, {
    relative = 'editor',
    row = 0,
    col = t.col,
    width = width,
    height = t.height,
    style = 'minimal',
    border = 'rounded',
    focusable = false,
    fixed = true,
    zindex = 90,
    title = { { (' %s '):format(opts.title or style[1]), style[2] } },
  })
  vim.wo[t.win].winhighlight = 'NormalFloat:Normal,FloatBorder:' .. style[2]
  stack[#stack + 1] = t
  local from, to = vim.o.columns, vim.o.columns - width - 3
  tween(180, function(k)
    if not api.nvim_win_is_valid(t.win) then
      return false
    end
    t.col = from + (to - from) * k
    place()
  end)
  vim.defer_fn(function()
    dismiss(t)
  end, opts.timeout or 3000)
end)

vim.notify('12 plugins loaded in 48 ms')
vim.notify('neogit: build failed\nsee :Pep log', vim.log.levels.ERROR, { title = 'pep' })
