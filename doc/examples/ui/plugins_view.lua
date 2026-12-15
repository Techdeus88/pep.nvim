-- The plugins view that dashboard.lua and drawer.lua show: tabs, plugin rows in three
-- styles, and keys that act on them. It owns a buffer; they own the window around it.
-- It reads pep's own records; where pep manages nothing, it shows sample plugins, and
-- the keys act on those.
--
--   <CR>, double click  a plugin's details     u / U  update it / all
--   s                   next row style         c      check for updates
--   <Tab>, 1-3          switch tabs            L / B  load it / build it
--
-- Not run by itself. Each dofile() of it is one view:
--   local view = dofile('examples/ui/plugins_view.lua')
--   local win = vim.api.nvim_open_win(view.buf, true, { split = 'right' })
--   view.attach(win)

local M = {}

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

M.tween = tween

local api = vim.api
local ns = api.nvim_create_namespace('demo.plugins')

-- Data ------------------------------------------------------------------------

-- `updates`, `check` and the like come from pep's add-ons, so each may not be there.
local has_pep, pep = pcall(require, 'pep')
local live = has_pep and #pep.plugins() > 0

-- The fields of a pep.Plugin that a row shows.
local gh = 'https://github.com/'
local sample = {
  { name = 'mini.nvim', src = gh .. 'nvim-mini/mini.nvim', state = 'loaded', reason = 'now', order = 1, when = 'now' },
  { name = 'plenary.nvim', src = gh .. 'nvim-lua/plenary.nvim', state = 'loaded', reason = 'dep of telescope.nvim' },
  { name = 'telescope.nvim', src = gh .. 'nvim-telescope/telescope.nvim', state = 'loaded', reason = 'cmd Telescope' },
  { name = 'nvim-treesitter', src = gh .. 'nvim-treesitter/nvim-treesitter', state = 'pending', when = 'later' },
  { name = 'neogit', src = gh .. 'NeogitOrg/neogit', state = 'pending', when = 'trigger' },
  { name = 'gitsigns.nvim', src = gh .. 'lewis6991/gitsigns.nvim', state = 'pending', when = 'trigger' },
  { name = 'blink.cmp', src = gh .. 'Saghen/blink.cmp', state = 'failed', when = 'trigger' },
  { name = 'copilot.lua', src = gh .. 'zbirenbaum/copilot.lua', state = 'disabled', reason = 'cond', when = 'later' },
}
for i, p in ipairs(sample) do
  p.deps, p.rev, p.data = {}, vim.fn.sha256(p.name):sub(1, 40), {}
  p.order = p.state == 'loaded' and i or nil
end
sample[3].deps, sample[3].version, sample[3].order = { 'plenary.nvim' }, '0.1.x', 3
sample[5].triggers = { cmd = { 'Neogit' }, keys = { { lhs = '<leader>gg' } } }
sample[6].triggers = { event = { 'BufReadPre', 'BufNewFile' } }
sample[7].err = "module 'blink.cmp.fuzzy' not found"

---@return pep.Plugin[]
local function plugins()
  return live and pep.plugins() or sample --[[@as pep.Plugin[] ]]
end

---@type table<string, { from: string, to: string, commits: integer }>
local sample_updates = {
  ['mini.nvim'] = { from = sample[1].rev, to = vim.fn.sha256('a'), commits = 4 },
  ['neogit'] = { from = sample[5].rev, to = vim.fn.sha256('b'), commits = 1 },
}

---@return table<string, { from: string, to: string, commits: integer }>
local function updates()
  if live then
    return pep.updates and pep.updates() or {}
  end
  return sample_updates
end

local function version(p)
  local v = p.version and tostring(p.version) or 'default'
  return #v == 40 and v:match('^%x+$') and v:sub(1, 7) or v
end

local function commit(p)
  -- pep reads it from disk when something asks, and keeps it on the record.
  return live and require('pep.disk').rev(p) or p.rev or '-'
end

local function source(p)
  return p.dir and vim.fn.fnamemodify(p.dir, ':~') or (p.src:gsub('^https://github%.com/', ''):gsub('%.git$', ''))
end

--- What loads a plugin that waits: `:Neogit <leader>gg`.
local function triggers(p)
  if p.when ~= 'trigger' then
    return p.when or 'not started'
  end
  local out = {}
  for kind, values in vim.spairs(p.triggers or {}) do
    for _, v in ipairs(values) do
      v = type(v) == 'table' and v.lhs or tostring(v)
      out[#out + 1] = kind == 'cmd' and ':' .. v or (v:gsub('^FileType ', 'ft '))
    end
  end
  return #out > 0 and table.concat(out, ' ') or 'with a plugin that needs it'
end

--- Why a plugin is where it is: what loaded it, what will, or what went wrong.
local function why(p)
  if p.state == 'failed' then
    -- Without the file it came from: the details have that.
    return ((p.err or 'failed'):match('[^\n]*'):gsub('%S+:%d+: ', '')), 'DiagnosticError'
  elseif p.state == 'loaded' or p.state == 'disabled' then
    return p.reason or '', 'Comment'
  end
  return triggers(p), 'Special'
end

-- Rows ------------------------------------------------------------------------
-- A row is { plugin?, left, right? }, its sides lists of { text, highlight }.

--- Cells a row fills. A window wider than this keeps the right side of its rows near the left.
local function row_width()
  return 96
end

local icons = {
  loaded = { '●', 'DiagnosticOk' },
  loading = { '◐', 'DiagnosticInfo' },
  failed = { '✗', 'DiagnosticError' },
  disabled = { '⊘', 'Comment' },
}
local spinner = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

local function icon(p)
  if p.activity then
    return { spinner[math.floor(vim.uv.hrtime() / 8e7) % #spinner + 1], 'DiagnosticInfo' }
  end
  return icons[p.state] or { '○', 'Comment' }
end

--- `s` in exactly `width` cells, cut with … when it is longer.
local function fit(s, width)
  if vim.fn.strdisplaywidth(s) > width then
    s = vim.fn.strcharpart(s, 0, width - 1) .. '…'
  end
  return s .. (' '):rep(width - vim.fn.strdisplaywidth(s))
end

--- The right side of a row: its meter while pep works on it, or its pending update.
local function badge(p)
  if p.activity then
    local full = p.percent and math.floor(p.percent / 10) or 0
    return {
      { p.activity .. ' ', 'Comment' },
      { p.percent and ('━'):rep(full) or '', 'DiagnosticInfo' },
      { p.percent and ('━'):rep(10 - full) .. (' %3d%% '):format(p.percent) or '', 'Comment' },
    }
  end
  local u = updates()[p.name]
  if not u then
    return nil
  end
  return { { u.commits > 0 and ('↑ %d '):format(u.commits) or '↓ ', 'DiagnosticWarn' } }
end

local styles = {}

-- One line each, under a heading per state.
styles[1] = function(rows, list)
  -- What the name leaves, less room for a meter on the right.
  local width = math.max(18, row_width() - 58)
  local sections = {
    { 'Working' },
    { 'Failed', failed = true },
    { 'Loaded', loaded = true, loading = true },
    { 'Waiting', pending = true, registered = true },
    { 'Off', disabled = true },
  }
  for i, section in ipairs(sections) do
    local here = vim.tbl_filter(function(p)
      if i == 1 or p.activity then
        return i == 1 and p.activity ~= nil
      end
      return section[p.state] == true
    end, list)
    if #here > 0 then
      rows[#rows + 1] = { left = { { ' ' .. section[1], 'Title' }, { (' %d'):format(#here), 'Comment' } } }
      for _, p in ipairs(here) do
        local text, hl = why(p)
        rows[#rows + 1] = {
          plugin = p,
          left = { { '   ' }, icon(p), { ' ' .. fit(p.name, 24) .. ' ' }, { fit(text, width), hl } },
          right = badge(p),
        }
      end
      rows[#rows + 1] = { left = {} }
    end
  end
end

-- A table, one column per fact.
styles[2] = function(rows, list)
  local line = ' %s %s %s %s'
  rows[#rows + 1] = {
    left = {
      { '  ' .. line:format(fit('Plugin', 20), fit('State', 10), fit('Loaded by', 18), fit('Version', 9)), 'Title' },
      { ' Commit', 'Title' },
    },
  }
  for _, p in ipairs(list) do
    local text, hl = why(p)
    rows[#rows + 1] = {
      plugin = p,
      left = {
        { ' ' },
        icon(p),
        { ' ' .. fit(p.name, 20) .. ' ' },
        { fit(p.activity or p.state, 10) .. ' ', p.activity and 'DiagnosticInfo' or icon(p)[2] },
        { fit(text, 18) .. ' ', hl },
        { fit(version(p), 9) .. ' ' },
        { commit(p):sub(1, 7), 'Comment' },
      },
      right = not p.activity and badge(p) or p.percent and { { ('%d%% '):format(p.percent), 'DiagnosticInfo' } } or nil,
    }
  end
end

-- A card of three lines, its edge in the color of its state.
styles[3] = function(rows, list)
  for _, p in ipairs(list) do
    local text, hl = why(p)
    local edge = { ' ▎ ', icon(p)[2] }
    rows[#rows + 1] = { plugin = p, left = { edge, { p.name, 'Title' } }, right = { { p.state .. ' ', icon(p)[2] } } }
    rows[#rows + 1] = {
      plugin = p,
      left = { edge, { ('%s · %s · %s'):format(source(p), version(p), commit(p):sub(1, 7)), 'Comment' } },
    }
    rows[#rows + 1] = { plugin = p, left = { edge, { text, hl } }, right = badge(p) }
    rows[#rows + 1] = { left = {} }
  end
end

--- What <CR> opens under a row.
local function details(p)
  local u = updates()[p.name]
  local out = {}
  for _, d in ipairs({
    { 'source', source(p) },
    { 'path', p.path and vim.fn.fnamemodify(p.path, ':~') },
    { 'version', version(p) },
    { 'commit', commit(p):sub(1, 12) },
    { 'update', u and ('%s → %s (%d)'):format(u.from:sub(1, 7), u.to:sub(1, 7), u.commits) },
    { 'loads on', triggers(p) },
    { 'loaded', p.order and ('#%d, %s'):format(p.order, p.reason or '') },
    { 'needs', #p.deps > 0 and table.concat(p.deps, ', ') },
    { 'declared', p.origin and vim.fn.fnamemodify(p.origin.file, ':~:.') },
    { 'error', p.err and p.err:match('[^\n]*') },
  }) do
    if d[2] then
      out[#out + 1] = {
        plugin = p,
        left = {
          { '     │ ', 'Comment' },
          { fit(d[1], 10), 'Comment' },
          { d[2], d[1] == 'error' and 'DiagnosticError' },
        },
      }
    end
  end
  return out
end

-- View ------------------------------------------------------------------------

local tab, style, win, bar_end = 1, 1, nil, ''
local open = {} ---@type table<string, true> plugins whose details show
local at = {} ---@type table<integer, pep.Plugin> line -> the plugin on it
local buf = api.nvim_create_buf(false, true)
M.buf = buf
vim.bo[buf].bufhidden = 'wipe'
vim.bo[buf].filetype = 'demo-plugins'

local function with_updates()
  return vim.tbl_filter(function(p)
    return updates()[p.name] ~= nil
  end, plugins())
end

local tabs = {
  {
    name = 'Plugins',
    rows = function()
      local list, loaded = plugins(), 0
      for _, p in ipairs(list) do
        loaded = loaded + (p.state == 'loaded' and 1 or 0)
      end
      local ms = live and pep.base_stats().startup_ms or 41
      local text = (' %d plugins · %d loaded · started in %.0f ms'):format(#list, loaded, ms)
      local rows = { { left = { { text .. (live and '' or ' · sample data'), 'Comment' } } }, { left = {} } }
      styles[style](rows, list)
      return rows
    end,
  },
  {
    name = 'Updates',
    count = function()
      return #with_updates()
    end,
    rows = function()
      local rows = { { left = {} } }
      styles[style](rows, with_updates())
      return #with_updates() > 0 and rows or { { left = { { ' No updates known. Press c to check.', 'Comment' } } } }
    end,
  },
  {
    name = 'Log',
    rows = function()
      local lines = {
        '09:41:02.118 +     41.2ms INFO  [pep] sample log line',
        '09:41:02.131 +     54.0ms ERROR [blink.cmp] failed',
      }
      if live then
        local path = require('pep.log').path
        lines = vim.uv.fs_stat(path) and vim.fn.readfile(path, '', -500) or { 'Nothing logged this session.' }
      end
      local levels = { ERROR = 'DiagnosticError', WARN = 'DiagnosticWarn', DEBUG = 'Comment' }
      return vim.tbl_map(function(l)
        return { left = { { ' ' .. l, levels[l:match('ms (%u+)')] } } }
      end, lines)
    end,
  },
}

if live and not pep.updates then
  table.remove(tabs, 2)
end

--- Scroll to the first line. A window that opens small has scrolled to its cursor.
function M.top()
  api.nvim_win_call(win or 0, function()
    vim.fn.winrestview({ topline = 1 })
  end)
end

--- Draw the tab, with the cursor on the plugin it was on, or on the first one.
---@param fresh? boolean another tab or style
local function render(fresh)
  if not (win and api.nvim_win_is_valid(win)) then
    return
  end
  local bar = {}
  for i, t in ipairs(tabs) do
    local n = t.count and t.count() or 0
    local label = t.name .. (n > 0 and (' %d'):format(n) or '')
    bar[i] = ('%%#%s#%%%d@v:lua.DemoPluginsTab@ %d %s %%X'):format(i == tab and 'PmenuSel' or 'Comment', i, i, label)
  end
  vim.wo[win].winbar = table.concat(bar, '%* ') .. '%*' .. bar_end

  local cursor = api.nvim_win_get_cursor(win)
  local was, offset = at[cursor[1]], 0
  while was and at[cursor[1] - offset - 1] == was do
    offset = offset + 1
  end

  local rows = {}
  local drawn = tabs[tab].rows()
  for i, row in ipairs(drawn) do
    rows[#rows + 1] = row
    local p = row.plugin
    if p and open[p.name] and not (drawn[i + 1] and drawn[i + 1].plugin == p) then
      vim.list_extend(rows, details(p))
    end
  end

  at = {}
  local lines, marks, first = {}, {}, {}
  for i, row in ipairs(rows) do
    local text = ''
    for _, part in ipairs(row.left) do
      if part[2] then
        marks[#marks + 1] = { i - 1, #text, { end_col = #text + #part[1], hl_group = part[2] } }
      end
      text = text .. part[1]
    end
    if row.right then
      local cells = 0
      for _, part in ipairs(row.right) do
        cells = cells + vim.fn.strdisplaywidth(part[1])
      end
      local col = row_width() - cells
      local fits = vim.fn.strdisplaywidth(text) < col and row_width() < api.nvim_win_get_width(win)
      marks[#marks + 1] = {
        i - 1,
        0,
        { virt_text = row.right, virt_text_pos = 'eol_right_align', virt_text_win_col = fits and col or nil },
      }
    end
    lines[i], at[i] = text, row.plugin
    if row.plugin then
      first[row.plugin] = first[row.plugin] or i
      first.any = first.any or i
    end
  end
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, ns, m[1], m[2], m[3])
  end

  local line = was and first[was]
  if line then
    while offset > 0 and at[line + offset] ~= was do
      offset = offset - 1
    end
    line = line + offset
  elseif fresh then
    line = first.any or 1
  else
    line = math.min(cursor[1], #lines)
  end
  api.nvim_win_set_cursor(win, { line, line == cursor[1] and cursor[2] or 0 })
  if fresh then
    M.top()
  end
end

-- Spinners and meters move by themselves, so it redraws while any plugin is busy.
local ticking = false
function M.refresh()
  if not (win and api.nvim_win_is_valid(win)) then
    return
  end
  -- The log stays still, so you can read and select it.
  if tab ~= 3 then
    render()
  end
  local function busy()
    for _, p in ipairs(plugins()) do
      if p.activity then
        return true
      end
    end
    return false
  end
  if ticking or not busy() then
    return
  end
  ticking = true
  ---@async
  local function run()
    while api.nvim_win_is_valid(win) and busy() do
      vim.async.sleep(80)
      if tab ~= 3 then
        render()
      end
    end
    ticking = false
  end
  vim.async.run(run)
end

local function go(i)
  tab, at = (i - 1) % #tabs + 1, {}
  render(true)
end
-- A click on a tab presses its key in the window clicked, so two views never mix.
function _G.DemoPluginsTab(i)
  api.nvim_set_current_win(vim.fn.getmousepos().winid)
  api.nvim_feedkeys(tostring(i), 'm', false)
end

-- Actions ---------------------------------------------------------------------

--- Play a kind of work on a sample plugin.
local function pretend(p, what, metered, done)
  if p.activity then
    return
  end
  p.activity = what
  tween(1500, function(t)
    p.percent = metered and math.floor(100 * t) or nil
  end, function()
    p.activity, p.percent = nil, nil
    done(p)
    M.refresh()
  end)
end

local found = vim.deepcopy(sample_updates)
local fake = {
  check = function(p)
    pretend(p, 'checking', true, function()
      local u = found[p.name]
      sample_updates[p.name] = u and { from = p.rev, to = vim.fn.sha256(p.rev), commits = u.commits }
    end)
  end,
  update = function(p)
    if sample_updates[p.name] then
      pretend(p, 'updating', true, function()
        p.rev, sample_updates[p.name] = sample_updates[p.name].to, nil
      end)
    end
  end,
  build = function(p)
    pretend(p, 'building', false, function() end)
  end,
  load = function(p)
    if p.state == 'pending' then
      p.state, p.reason, p.order = 'loaded', 'command', 9
    end
  end,
}

--- Run one of :Pep's subcommands on a plugin, or on all of them.
---@param sub 'check'|'update'|'build'|'load'
---@param all? boolean
local function act(sub, all)
  local p = at[vim.fn.line('.')]
  if not (all or p) then
    return
  end
  if live then
    require('pep.command').run({ sub, not all and p.name or nil }, false)
  else
    vim.iter(all and plugins() or { p }):each(fake[sub])
  end
  M.refresh()
end

-- Keys ------------------------------------------------------------------------

local function map(lhs, fn)
  vim.keymap.set('n', lhs, fn, { buf = buf, nowait = true })
end
local function toggle()
  local p = at[vim.fn.line('.')]
  if p then
    open[p.name] = not open[p.name] or nil
    render()
  end
end
map('<CR>', toggle)
map('<2-LeftMouse>', toggle)
map('s', function()
  style = style % #styles + 1
  render(true)
end)
map('<Tab>', function()
  go(tab + 1)
end)
map('<S-Tab>', function()
  go(tab - 1)
end)
for i = 1, #tabs do
  map(tostring(i), function()
    go(i)
  end)
end
for lhs, sub in pairs({ u = 'update', L = 'load', B = 'build' }) do
  map(lhs, function()
    act(sub)
  end)
end
map('U', function()
  act('update', true)
end)
if not live or pep.check then
  map('c', function()
    act('check', true)
  end)
end

--- The keys worth showing, as { text, highlight } pairs.
M.hints = {}
local check_hint = (not live or pep.check) and 'c check' or ''
for _, hint in ipairs({ '<CR> details', 's style', 'u update', check_hint, 'q close' }) do
  local key, what = hint:match('^(%S+)(.*)$')
  if key then
    vim.list_extend(M.hints, { { ' ' .. key, 'Special' }, { what .. ' ', 'Comment' } })
  end
end

--- Show the view in `window`, which has its buffer already, until that closes.
---@param window integer
---@param opts? { width?: (fun(): integer), bar_end?: string } width: the cells a row fills;
---bar_end: what follows the tabs in the winbar
function M.attach(window, opts)
  opts = opts or {}
  win, bar_end, row_width = window, opts.bar_end or '', opts.width or row_width
  for name, value in pairs({ cursorline = true, wrap = false, number = false, relativenumber = false }) do
    api.nvim_set_option_value(name, value, { win = win, scope = 'local' })
  end
  render(true)
  M.refresh()

  -- pep says when something changed. Many changes at once draw once.
  local listening, queued = {}, false
  for _, name in ipairs(live and { 'Register', 'State', 'Activity', 'Checked', 'Pack', 'Updated', 'Deleted' } or {}) do
    listening[#listening + 1] = pep.on(name, function()
      if not queued then
        queued = true
        vim.schedule(function()
          queued = false
          M.refresh()
        end)
      end
    end)
  end
  api.nvim_create_autocmd('BufWipeout', {
    buf = buf,
    once = true,
    callback = function()
      for _, off in ipairs(listening) do
        off()
      end
    end,
  })
end

return M
