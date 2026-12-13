-- The drawer's details and Triggers view: what pep did with a plugin step by step and where
-- it is from, what waits for each trigger and when it fired, and the keys always in sight.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local handler = require('pep.handler')

local src, dir = H.own('gamma')
H.sh({ 'git', '-c', 'tag.gpgsign=false', 'tag', '-f', 'v1.2.0' }, dir)
pep.setup({
  confirm = false,
  addons = { ui = true },
  specs = {
    {
      { H.src('alpha.nvim'), load = 'now', init = function() end, config = function() end },
      { H.src('beta.nvim'), load = 'later' },
      { src, name = 'gamma', version = 'v1.2.0', cmd = { 'GammaGo', 'GammaStop' }, build = 'echo built' },
      { H.src('vimmy'), event = 'User VimmyGo', deps = { H.src('cmdy') } },
      { H.src('opy'), event = 'User VimmyGo', deps = { H.src('cmdy') } },
      { H.src('oncy'), ft = 'zig', keys = { { 'gO', mode = { 'n', 'x' } } } },
      {
        H.src('entery'),
        event = 'User Broken',
        config = function()
          error('broken')
        end,
      },
      { H.src('cargo'), cmd = 'CargoGo', cond = false },
    },
  },
})

---@return string[]
local function lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end
--- The first line with `text`, without what comes before that.
---@param text string plain
---@return string? line, integer? number
local function find(text)
  for i, line in ipairs(lines()) do
    local at = line:find(text, 1, true)
    if at then
      return line:sub(at), i
    end
  end
end
---@param text string
local function go(text)
  vim.api.nvim_win_set_cursor(0, { assert(select(2, find(text)), text), 0 })
end
---@param text string
local function shows(text)
  H.wait(function()
    return find(text) ~= nil
  end, '`' .. text .. '` in ' .. table.concat(lines(), '\n'))
end
--- How far each task of a plugin is.
---@param name string
---@return table<string, string>
local function tasks(name)
  local res = {}
  for _, t in ipairs(require('pep.addons.ui.plugins').tasks(H.plugin(name))) do
    res[t.name:match('^%S+')] = t.how
  end
  return res
end

H.after_startup(function()
  H.wait(function()
    return H.plugin('beta.nvim').state == 'loaded' and not H.plugin('gamma').activity
  end, 'startup')
  vim.o.columns, vim.o.lines = 100, 60
  pep.open()

  -- Dependencies: all that need it, whatever loaded it.
  H.eq(find('cmdy'):match('↳.*'), '↳ dep: vimmy, opy', 'a dependency names what needs it')
  vim.cmd('doautocmd User VimmyGo')
  shows('● loaded cmdy')
  H.eq(find('cmdy'):match('↳.-→'), '↳ dep: vimmy, opy →', 'also when one of them loaded it')

  -- Details.
  go('waiting gamma')
  local count = #lines()
  H.press('<CR>')
  shows('v1.2.0')
  local text = table.concat(lines(), '\n')
  local gamma = H.plugin('gamma')
  for label, want in pairs({
    load = 'not loaded',
    url = src:sub(1, 40),
    origin = 'ui_views.lua  (spec 3)',
    version = 'v1.2.0',
    tag = 'v1.2.0',
    branch = '—',
    commit = H.sh({ 'git', 'rev-parse', 'HEAD' }, dir),
  }) do
    -- On its own row: git is still being asked for some.
    H.wait(function()
      return (find(label .. ':') or ''):find(want, 1, true) ~= nil
    end, label .. ' in ' .. text)
  end
  H.eq(find('dir:'):find(vim.fn.fnamemodify(gamma.path, ':~'):sub(1, 40), 1, true) ~= nil, true, 'dir')
  H.eq(find('● Build') ~= nil and find('○ packadd (rtp)') ~= nil and find('○ Load (cmd)') ~= nil, true, 'tasks')
  H.eq(vim.api.nvim_get_current_line():find('gamma') ~= nil, true, 'the cursor stays')

  -- Keys work on the plugin from its details too; <Enter> there closes them.
  H.press('3j')
  H.press('l')
  shows('● loaded gamma')
  H.eq(find('load:'):match('#%d+'), '#' .. gamma.order, 'its place in the load order')
  H.press('<CR>')
  H.eq({ #lines(), vim.api.nvim_get_current_line():find('gamma') ~= nil }, { count, true }, 'closed, back on its row')

  -- Tasks: done, waiting, failed, under way.
  H.eq(tasks('alpha.nvim'), {
    Register = 'done',
    Normalize = 'done',
    Install = 'done',
    Init = 'done',
    packadd = 'done',
    Load = 'done',
    After = 'done',
  }, 'a loaded plugin; Build only where there is one')
  local alpha = H.plugin('alpha.nvim')
  H.eq({ alpha.steps.init.ok, alpha.steps.config.ok, alpha.step }, { true, true }, 'each part is recorded')
  H.eq(tasks('oncy').Load, 'default', 'one that waits')
  H.eq(tasks('gamma').Build, 'done', 'built')
  vim.cmd('doautocmd User Broken')
  shows('✗ failed entery')
  local e = tasks('entery')
  H.eq({ e.packadd, e.Load, e.After }, { 'done', 'failed', 'default' }, 'one whose config failed')
  gamma.activity = 'building'
  H.eq(tasks('gamma').Build, 'working', 'under way')
  gamma.activity = 'installing'
  H.eq(tasks('gamma').Install, 'working', 'under way')
  gamma.activity = nil

  -- The keys: below the bar where that is too narrow, and there as you scroll.
  H.eq(
    lines()[1]:find('^ <space> select  <enter> details  l load  u/U update  c/C check  d delete') ~= nil,
    true,
    'keys'
  )
  go('loaded gamma')
  H.press('<CR>')
  H.wait(function()
    return vim.api.nvim_win_get_height(0) == 29
  end, 'it to slide up')
  vim.wait(50)
  vim.api.nvim_win_resize(0, -1, 6, {})
  H.press('G')
  vim.cmd.redraw()
  vim.api.nvim_exec_autocmds('WinScrolled', { pattern = tostring(vim.api.nvim_get_current_win()) })
  local ns = vim.api.nvim_get_namespaces()['pep.ui.keys']
  local mark = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })[1]
  H.eq(mark and mark[2] + 1, vim.fn.line('w0'), 'the keys are on the first line in view')
  vim.api.nvim_win_resize(0, -1, 40, {})
  vim.o.columns = 200
  vim.api.nvim_exec_autocmds('VimResized', {})
  H.eq(vim.wo.winbar:find('<enter>') ~= nil and lines()[1]:find('<space>') == nil, true, 'or on the bar, with room')

  -- Triggers.
  H.press('<Tab>')
  H.eq(find('Events'), 'Events 2', 'none of those waits')
  H.eq(find('User VimmyGo'):find('^User VimmyGo ● ● fired at %d+%.%d+m?s$') ~= nil, true, 'fired, with when')
  H.eq(find('User Broken'):find('^User Broken ✗ fired at ') ~= nil, true, 'and failed')
  H.eq(find('Filetypes'), 'Filetypes 1  1 waiting to fire', 'a group')
  H.eq(find('zig'), 'zig ○ 1 waiting', 'what waits')
  H.eq(find('gO'), 'gO n x ○ 1 waiting', 'a key, with its modes')
  H.eq(find(':GammaGo'), ':GammaGo ● never fired', 'one whose plugin loaded without it')
  H.eq(find('CargoGo'), nil, 'nothing that is off')
  H.eq(find('now'), 'now ● all loaded', 'Schedule: now')
  H.eq(find('later'), 'later ● all loaded', 'later')
  H.eq(find('dependencies'), 'dependencies ● all loaded', 'and what loads with another')
  go('User VimmyGo')
  H.press('<CR>')
  H.eq(find('loaded vimmy'), 'loaded vimmy by event User VimmyGo', 'open: its plugins, and what loaded each')
  H.press('j')
  H.press('<CR>')
  H.eq({ find('loaded vimmy'), vim.api.nvim_get_current_line():find('VimmyGo') ~= nil }, { nil, true }, 'closed')
  go('Filetypes')
  H.press('<CR>')
  H.eq({ find('zig'), (find('Filetypes')) }, { nil, 'Filetypes 1  1 waiting to fire' }, 'a group closes')
  H.press('<CR>')
  vim.bo[vim.fn.bufadd('a.zig')].filetype = 'zig'
  shows('zig ● fired at')
  H.eq(type(handler.fired['event FileType zig']), 'number', 'the core knows when')
end)
