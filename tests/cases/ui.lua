-- The ui add-on: a drawer with a row per plugin, in load order, that follows what pep does;
-- keys that select, check, load, update and delete; a log that grows as things happen; and
-- nothing left behind when it closes.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local addon, events = require('pep.addon'), require('pep.events')

local src, dir = H.own('gamma')
pep.setup({
  confirm = false,
  addons = { ui = true, updates = true, messages = true },
  specs = {
    {
      { H.src('entery'), ft = 'lua' },
      { H.src('oncy'), event = 'User OncyGo' },
      { H.src('opy'), keys = 'gO' },
      { src, name = 'gamma', cmd = 'GammaGo' },
      { H.src('beta.nvim'), load = 'later' },
      { H.src('alpha.nvim'), load = 'now' },
      { H.src('vimmy'), cmd = 'VimmyGo', deps = { 'cmdy' } },
      { H.src('cmdy'), event = 'User Never' },
      { H.src('cargo'), cmd = 'CargoGo', cond = false },
      { H.src('argy'), cmd = 'ArgyGo', enabled = false, deps = { H.src('modly') } },
    },
  },
})

---@return string[]
local function lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end
---@param name string
---@return string? line, integer? number
local function row(name)
  for i, line in ipairs(lines()) do
    if H.row_name(line) == name then
      return line, i
    end
  end
end
---@param name string
---@param pattern string
local function becomes(name, pattern)
  H.wait(function()
    return (row(name) or ''):find(pattern) ~= nil
  end, ('the row of %s to say %s'):format(name, pattern), 10000)
end
---@param name string
local function go(name)
  vim.api.nvim_win_set_cursor(0, { assert(select(2, row(name))), 0 })
end
---@return string
local function bar()
  return (vim.wo.winbar:gsub('%%#%w+#', ''))
end

H.after_startup(function()
  H.eq(package.loaded['pep.addons.ui.drawer'], nil, 'not loaded until it opens')
  H.wait(function()
    return H.plugin('beta.nvim').state == 'loaded'
  end, 'beta')
  local before = { wins = #vim.api.nvim_list_wins(), bufs = #vim.api.nvim_list_bufs() }

  H.forget_done()
  vim.cmd('Pep')
  H.eq(vim.bo.filetype, 'pep', 'the bare :Pep opens it')
  local names = {}
  for _, line in ipairs(lines()) do
    names[#names + 1] = H.row_name(line)
  end
  H.eq(
    names,
    { 'alpha.nvim', 'beta.nvim', 'gamma', 'cmdy', 'vimmy', 'opy', 'oncy', 'entery', 'cargo', 'modly', 'argy' },
    'now, later, cmd, keys, event, ft; a dependency before what needs it; what is off last'
  )
  H.eq(bar():find('Plugins 11') ~= nil, true, 'the bar: the views')
  H.eq(bar():find('startup %d+%.%dms') ~= nil, true, 'and how long startup took')
  local sha = H.sh({ 'git', 'rev-parse', '--short=7', 'HEAD' }, dir)
  H.eq(
    row('gamma') == '   ○ gamma ' .. sha .. ' ❯ cmd GammaGo',
    true,
    'status, name, commit, load, one space between'
  )
  H.eq(
    row('alpha.nvim'):find('● alpha%.nvim %x+ » now → %d+%.%dms ') ~= nil,
    true,
    'and how long one that loaded took'
  )
  H.eq(row('cargo'):find('⊗ cargo .*cond is false') ~= nil, true, 'cond = false')
  H.eq(vim.trim(row('modly')):find('^◌ modly %S+$') ~= nil, true, 'one only plugins that are off need: no word on it')
  H.eq(row('argy'):find('⊘ argy .*enabled = false') ~= nil, true, 'enabled = false')
  H.wait(function()
    return vim.api.nvim_win_get_height(0) == math.floor((vim.o.lines - vim.o.cmdheight) / 2)
  end, 'it to slide up to half the screen')

  -- It follows what happens elsewhere, and the cursor stays on its plugin.
  go('opy')
  vim.cmd('doautocmd User OncyGo')
  becomes('oncy', '● oncy .*event User OncyGo')
  H.eq(vim.api.nvim_get_current_line():find('opy') ~= nil, true, 'the cursor stays')

  -- Load: one cond turned off, and one that `enabled = false` keeps off.
  H.eq(vim.uv.fs_stat(require('pep.disk').path_of(H.plugin('cargo'))) ~= nil, true, 'cond = false is installed')
  go('cargo')
  H.press('L')
  becomes('cargo', '● cargo .*:Pep load')
  go('argy')
  H.press('L')
  H.wait(function()
    return H.noted('^`argy` stays off')
  end, 'it to say why')
  H.eq(H.plugin('argy').state, 'disabled', 'and it stays off')

  -- Select, then check and update.
  H.commit(dir, 'one')
  go('gamma')
  H.press('<Space>')
  H.eq(bar():find('1 selected') ~= nil, true, 'selected')
  H.eq(row('gamma'):find('✓') ~= nil, true, 'and marked')
  H.eq(vim.api.nvim_get_current_line():find('cmdy') ~= nil, true, 'and on to the next')
  go('gamma')
  H.press('<Space>')
  H.eq(bar():find('selected'), nil, 'and not')
  go('gamma')
  H.press('V')
  H.press('j')
  H.press('<Space>')
  H.eq(bar():find('2 selected') ~= nil, true, 'several, in visual mode')
  local checked
  events.on('Checked', function(d)
    checked = d.names
  end)
  H.press('c')
  becomes('gamma', '↑1')
  table.sort(checked)
  H.eq(checked, { 'cmdy', 'gamma' }, 'a check of those only')
  H.eq(bar():find('selected'), nil, 'which are no longer selected')
  go('gamma')
  H.press('u')
  local new = H.sh({ 'git', 'rev-parse', '--short=7', 'HEAD' }, dir)
  becomes('gamma', ' ' .. new .. ' ')

  -- Delete, after a yes.
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.fn.confirm = function()
    return 1
  end
  go('opy')
  H.press('d')
  becomes('opy', '× deleted')

  -- Never every plugin for want of one under the cursor, unless you ask for that.
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  checked = nil
  H.press('c')
  H.press('u')
  vim.wait(100)
  H.eq(checked, nil, 'on no plugin, nothing')
  H.press('C')
  H.wait(function()
    return checked ~= nil and #checked > 4
  end, 'C to check them all')
  H.commit(dir, 'two')
  H.press('U')
  becomes('gamma', ' ' .. H.sh({ 'git', 'rev-parse', '--short=7', 'HEAD' }, dir) .. ' ')

  -- The log.
  H.press('<S-Tab>')
  local text = table.concat(lines(), '\n')
  H.eq(text:find('loaded alpha.nvim by now') ~= nil, true, 'Logs: the steps')
  H.eq(text:find('updated 1 plugin: gamma') ~= nil, true, 'and the reports')
  events.report('hello')
  H.wait(function()
    return vim.api.nvim_get_current_line():find('hello$') ~= nil
  end, 'a new message, followed')
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  events.report('again')
  H.wait(function()
    return lines()[#lines()]:find('again$') ~= nil
  end, 'another')
  H.eq(vim.api.nvim_win_get_cursor(0)[1], 2, 'not followed from further up: the first message, below the keys')
  H.press('<Tab>')
  H.eq(row('gamma') ~= nil, true, 'and back')

  -- Closing.
  H.press('q')
  H.wait(function()
    return #vim.api.nvim_list_wins() == before.wins
  end, 'it to close')
  H.eq(#vim.api.nvim_list_bufs(), before.bufs, 'its buffer is gone')
  H.wait(function()
    return vim.tbl_isempty(addon.running.ui.tasks)
  end, 'its tasks to end')
  H.eq(events.has('State'), false, 'it no longer listens')

  -- What you set for its filetype wins.
  vim.api.nvim_create_autocmd('FileType', {
    pattern = 'pep',
    callback = function(ev)
      vim.wo.number = true
      vim.keymap.set('n', 'q', '<Nop>', { buffer = ev.buf, desc = 'mine' })
    end,
  })
  local main = vim.api.nvim_get_current_win()
  pep.open()
  H.eq({ vim.wo.number, vim.wo[main].number }, { true, false }, 'your options, in the drawer only')
  H.eq(vim.fn.maparg('q', 'n', false, true).desc, 'mine', 'your keys')
  pep.addon('ui', false)
  H.eq(events.has('Activity'), false, 'nothing listens')
  H.eq({ #vim.api.nvim_list_wins(), pep.open }, { before.wins }, 'off: gone at once')
end)
