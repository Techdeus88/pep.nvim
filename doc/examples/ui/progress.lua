-- Statusline meter and a native progress message. Replaces the statusline for this
-- session. Click the meter to cancel.
-- Needs Neovim 0.13. Run: :luafile doc/examples/ui/progress.lua

local api = vim.api
local eighths = { '▏', '▎', '▍', '▌', '▋', '▊', '▉' }
local job

local function meter(percent, width)
  local cells = percent / 100 * width
  local full = math.floor(cells)
  local part = eighths[math.floor((cells - full) * 8)] or ''
  local used = full + (part ~= '' and 1 or 0)
  return ('█'):rep(full) .. part .. (' '):rep(width - used)
end

function _G.DemoMeter()
  if not job then
    return ''
  end
  return ('%%#(%%#DiagnosticInfo#%%@v:lua.DemoCancel@%s%%X%%#) %d%%%% '):format(meter(job.percent, 12), job.percent)
end
function _G.DemoCancel()
  if job then
    job.cancelled = true
  end
end
vim.o.laststatus = 3
vim.o.statusline = ' %f %m%=%{%v:lua.DemoMeter()%}%l:%c '

local function report(status)
  api.nvim_echo({ { job.name } }, status ~= 'running', {
    id = 'demo.progress',
    kind = 'progress',
    source = 'demo',
    title = 'pep',
    percent = job.percent,
    status = status,
  })
  vim.cmd.redrawstatus()
end

---@async
local function run()
  job = { name = 'installing 12 plugins', percent = 0 }
  while job.percent < 100 and not job.cancelled do
    report('running')
    vim.async.sleep(40)
    job.percent = math.min(100, job.percent + 4)
  end
  report(job.cancelled and 'cancel' or 'success')
  job = nil
  vim.cmd.redrawstatus()
end
vim.async.run(run)
