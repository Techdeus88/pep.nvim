-- Pixel canvas: a terminal buffer with no process, two truecolor pixels per cell.
-- <Space> pauses, q closes.
-- Needs Neovim 0.13. Run: :luafile doc/examples/ui/canvas.lua

local api = vim.api
local W, H = math.min(60, vim.o.columns - 4), math.min(16, vim.o.lines - 6)
local buf = api.nvim_create_buf(false, true)
vim.bo[buf].bufhidden = 'wipe'
local win = api.nvim_open_win(buf, true, {
  relative = 'editor',
  width = W,
  height = H,
  style = 'minimal',
  border = 'rounded',
  row = math.floor((vim.o.lines - H) / 2) - 1,
  col = math.floor((vim.o.columns - W) / 2),
  title = ' plasma ',
  footer = ' <Space> pause  q close ',
})
local chan = api.nvim_open_term(buf, {}) -- after the window, so it takes its size
local paused, time = false, 0

local function pixel(x, y)
  local v = math.sin(x / 7 + time) + math.sin(y / 5 - time) + math.sin((x + y) / 9 + time / 2)
  local function channel(shift)
    return math.floor(127 + 127 * math.sin(v * 1.6 + shift))
  end
  return ('%d;%d;%d'):format(channel(0), channel(2.1), channel(4.2))
end

local function frame()
  local out = {}
  for y = 0, H - 1 do
    local line = {}
    for x = 0, W - 1 do
      line[#line + 1] = ('\27[38;2;%sm\27[48;2;%sm▀'):format(pixel(x, y * 2), pixel(x, y * 2 + 1))
    end
    out[#out + 1] = table.concat(line)
  end
  api.nvim_chan_send(chan, '\27[?25l\27[H' .. table.concat(out, '\r\n') .. '\27[0m')
end

vim.keymap.set('n', '<Space>', function()
  paused = not paused
end, { buf = buf, nowait = true })
vim.keymap.set('n', 'q', function()
  api.nvim_buf_delete(buf, { force = true })
end, { buf = buf, nowait = true })
---@async
local function run()
  while api.nvim_win_is_valid(win) do
    if not paused then
      time = time + 0.08
      frame()
    end
    vim.async.sleep(33)
  end
end
vim.async.run(run)
