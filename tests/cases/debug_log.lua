-- With `debug = true`, every step goes to pep.log: setup, the specs read, each install,
-- the load order, each load's steps, a trigger firing, require(), and the tasks behind them.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local log = require('pep.log')

pep.setup({
  confirm = false,
  debug = true,
  specs = {
    {
      { H.src('alpha.nvim'), cmd = 'AlphaCmd', opts = { x = 1 } },
      { H.src('beta.nvim'), lazy = true },
      { H.src('gamma'), load = 'now', build = 'echo built' },
    },
  },
})
H.eq(log.debug_on, true, 'debug is on')
require('beta')

--- The debug lines in the log, once `want` is among them.
---@param want string
---@return string
local function lines_with(want)
  local text = ''
  H.wait(function()
    local f = io.open(log.path)
    text = f and f:read('*a') or ''
    if f then
      f:close()
    end
    return text:find(want, 1, true) ~= nil
  end, want)
  return text
end

H.after_startup(function()
  vim.cmd('AlphaCmd go')
  local text = lines_with('[loader] alpha.nvim: loaded (cmd AlphaCmd)')
  for _, want in ipairs({
    '[setup] setup() from',
    '[spec] gamma: load now',
    '[install] batch of 3: 3 missing',
    '[graph] load order: 3 [',
    '[state] gamma: registered',
    '[state] gamma: pending -> loading (now)',
    '[handler] alpha.nvim: arm: triggers',
    '[loader] gamma: packadd',
    '[require] beta: from beta.nvim (pending)',
    '[trigger] cmd AlphaCmd fired: load 1 [alpha.nvim]',
    '[loader] alpha.nvim: config: require("alpha").setup(opts)',
    '[task] start pep load alpha.nvim',
    '[system] run sh -c echo built',
    '[build] gamma: done in',
    '[event] Load gamma (now)',
  }) do
    H.eq(text:find(want, 1, true) ~= nil, true, 'logged: ' .. want)
  end
  local line = text:match('[^\n]*%[loader%] gamma: loaded[^\n]*')
  H.eq(line:match('^%d%d:%d%d:%d%d%.%d%d%d %+[ %d.]+ms DEBUG %[loader%]') ~= nil, true, 'time, ms since start, scope')

  -- A report has the columns of the debug lines around it, whatever its level.
  local events = require('pep.events')
  events.report('for info')
  events.report('for warn', vim.log.levels.WARN, 'beta.nvim')
  events.report('for error', vim.log.levels.ERROR)
  text = lines_with('[pep] for error')
  for _, want in ipairs({ 'INFO  [pep] for info', 'WARN  [beta.nvim] for warn', 'ERROR [pep] for error' }) do
    local found = text:match('([^\n]*)' .. vim.pesc(want) .. '\n') or ''
    H.eq(found:match('^%d%d:%d%d:%d%d%.%d%d%d %+[ %d.]+ms $') ~= nil, true, 'time, ms since start: ' .. want)
    H.eq(#found, (line:find('DEBUG', 1, true) or 0) - 1, 'level in the same column: ' .. want)
  end
end)
