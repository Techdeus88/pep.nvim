-- The drawer: a split over the whole width that slides up to half the screen, a bar on top
-- with the views and how long startup took, and one view at a time below it.
--
--   <Tab>, <S-Tab>   the next view, the one before     q   close
--   In Plugins, on the plugins you selected, or else the one under the cursor:
--   <Space>          select it, or deselect it; in visual mode, all of those
--   a                select all, or none               <Esc>  select none
--   c  check for updates    l  load    u  update    d  delete, after a yes
--
-- Its filetype is `pep`, for keys and options of your own.
--
-- While it is open it listens to pep, and redraws when something happened: many events at
-- once draw once. Closing it ends all of that.

local async = require('pep.async')
local cells = require('pep.addons.ui.cells')
local events = require('pep.events')

local api = vim.api

local M = {}

-- How much of the screen it takes, and how long it slides, in ms.
local ratio, slide_up, slide_down = 0.5, 180, 140

-- The events that change what a view shows.
local heard = {
  'Register',
  'State',
  'Activity',
  'Load',
  'LoadError',
  'Pack',
  'Build',
  'BuildOutput',
  'Checked',
  'Progress',
  'Installed',
  'Updated',
  'Deleted',
  'Later',
  'Done',
  'Report',
  'Message',
}

local ns = api.nvim_create_namespace('pep.ui')
local cursor_ns = api.nvim_create_namespace('pep.ui.cursor')

---@class pep.Drawer
---@field closed boolean
---@field win integer
---@field buf integer
---@field focus fun()
---@field close fun() slide down, then finish
---@field finish fun() gone at once

--- Open it. Its tasks are the add-on's, so they end with that.
---@param me pep.Me
---@param enter boolean go to it
---@return pep.Drawer
function M.open(me, enter)
  require('pep.addons.ui.colors').set()
  local views = { require('pep.addons.ui.plugins'), require('pep.addons.ui.logs') }
  local tab = 1
  local selected = {} ---@type table<string, true> by name
  local at = {} ---@type table<integer, pep.Plugin> line -> the plugin on it
  local places = {} ---@type table<integer, integer[]> view -> where its cursor was
  local closing = false

  local main = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  pcall(api.nvim_buf_set_name, buf, 'pep://drawer')
  -- win = -1 splits the whole screen. Two rows to begin with: the bar needs one.
  local win = api.nvim_open_win(buf, enter, { split = 'below', win = -1, height = 2 })
  for name, value in pairs({
    cursorline = false,
    fillchars = 'eob: ',
    foldcolumn = '0',
    list = false,
    number = false,
    relativenumber = false,
    scrolloff = 1,
    sidescrolloff = 0,
    signcolumn = 'no',
    spell = false,
    statuscolumn = '',
    winfixbuf = true,
    winfixheight = true,
    winhighlight = 'Normal:PepNormal,NormalNC:PepNormal,EndOfBuffer:PepNormal,WinBar:PepBar,WinBarNC:PepBar',
    wrap = false,
  }) do
    api.nvim_set_option_value(name, value, { win = win, scope = 'local' })
  end

  ---@type pep.Drawer
  local self = { closed = false, win = win, buf = buf } ---@diagnostic disable-line: missing-fields
  local queue = events.stream(heard)
  local augroup = api.nvim_create_augroup('pep.ui', { clear = true })

  local function alive()
    return not self.closed and api.nvim_win_is_valid(win) and api.nvim_buf_is_valid(buf)
  end

  -- Drawing --------------------------------------------------------------------

  --- The names of what an action is about, in the order they show.
  ---@return string[]
  local function chosen()
    local names = {}
    if next(selected) then
      for _, p in vim.spairs(at) do
        if selected[p.name] then
          names[#names + 1] = p.name
        end
      end
    else
      local p = at[api.nvim_win_get_cursor(win)[1]]
      names[1] = p and p.name
    end
    return names
  end

  ---@return { [1]: string, [2]: string }[]
  local function hints()
    if tab ~= 1 then
      return { { 'tab', 'views' }, { 'q', 'close' } }
    end
    return {
      { 'space', 'select' },
      { 'l', 'load' },
      { 'u', 'update' },
      { 'c', 'check' },
      { 'd', 'delete' },
      { 'a', next(selected) and 'none' or 'all' },
      { 'tab', 'views' },
      { 'q', 'close' },
    }
  end

  --- The bar: the views, the keys as far as they fit, and how long startup took.
  local function draw_bar()
    local left = { { ' ✦ pep ', 'PepBrand' } }
    for i, view in ipairs(views) do
      local n = view.count()
      left[#left + 1] =
        { ('  %s%s  '):format(view.name, n > 0 and ' ' .. n or ''), i == tab and 'PepTabActive' or 'PepTab' }
    end
    local picked = vim.tbl_count(selected)
    if picked > 0 and tab == 1 then
      left[#left + 1] = { ('  ✓ %d selected'):format(picked), 'PepKey' }
    end
    local startup = require('pep').base_stats().startup_ms
    local right = { { ('  ↯ startup %s '):format(views[1].ms(startup)), 'PepStartup' } }
    local room = api.nvim_win_get_width(win) - cells.width(left) - cells.width(right) - 2
    local middle = {}
    for _, hint in ipairs(hints()) do
      local w = api.nvim_strwidth(hint[1] .. hint[2]) + 4
      if w > room then
        break
      end
      room = room - w
      middle[#middle + 1] = { ' ' .. hint[1], 'PepKey' }
      middle[#middle + 1] = { ' ' .. hint[2] .. '  ', 'PepBar' }
    end
    local text = {}
    for _, parts in ipairs({ left, { { '%=' } }, middle, right }) do
      for _, part in ipairs(parts) do
        text[#text + 1] = part[2] and ('%%#%s#%s'):format(part[2], (part[1]:gsub('%%', '%%%%'))) or part[1]
      end
    end
    vim.wo[win].winbar = table.concat(text)
  end

  --- Mark the row under the cursor.
  local function draw_cursor()
    api.nvim_buf_clear_namespace(buf, cursor_ns, 0, -1)
    local line = api.nvim_win_get_cursor(win)[1]
    if tab == 1 and not at[line] then
      return
    end
    api.nvim_buf_set_extmark(buf, cursor_ns, line - 1, 0, {
      line_hl_group = 'PepRowCursor',
      virt_text = { { '▌', 'PepCursorEdge' } },
      virt_text_pos = 'overlay',
      priority = 200,
    })
  end

  local function draw()
    if not alive() then
      return
    end
    local cursor = api.nvim_win_get_cursor(win)
    local was, last = at[cursor[1]], api.nvim_buf_line_count(buf)
    local rows = views[tab].rows(api.nvim_win_get_width(win), selected)

    local lines, marks = {}, {}
    at = {}
    for i, row in ipairs(rows) do
      local text = ''
      for _, part in ipairs(row) do
        if part[2] and part[1] ~= '' then
          marks[#marks + 1] = { i - 1, #text, { end_col = #text + #part[1], hl_group = part[2] } }
        end
        text = text .. part[1]
      end
      lines[i], at[i] = text, row.plugin
      if row.plugin and selected[row.plugin.name] then
        marks[#marks + 1] = { i - 1, 0, { line_hl_group = 'PepRowSelected', priority = 100 } }
      end
    end
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for _, m in ipairs(marks) do
      api.nvim_buf_set_extmark(buf, ns, m[1], m[2], m[3])
    end

    -- The cursor stays on its plugin; in the log, at the end when it was there.
    local line = math.min(cursor[1], #lines)
    if places[tab] then
      line, places[tab] = math.min(places[tab][1], #lines), nil
    elseif tab == 2 and cursor[1] == last then
      line = #lines
    elseif was and at[line] ~= was then
      for i, p in pairs(at) do
        line = p == was and i or line
      end
    end
    api.nvim_win_set_cursor(win, { line, 0 })
    draw_cursor()
    draw_bar()
  end

  -- Spinners and percents move between events, so it also redraws while something is busy.
  local spinning = false
  local function spin()
    if spinning or not views[tab].moving() then
      return
    end
    spinning = true
    me.task(
      'spinner',
      ---@async
      function()
        while alive() and views[tab].moving() do
          async.sleep(80)
          draw()
        end
        spinning = false
      end
    )
  end

  me.task(
    'drawer',
    ---@async
    function()
      while queue.next() and alive() do
        while queue.take() do
        end
        draw()
        spin()
        async.sleep(30)
      end
    end
  )

  -- The window ---------------------------------------------------------------------

  local function full_height()
    return math.max(2, math.floor((vim.o.lines - vim.o.cmdheight) * ratio))
  end

  --- The bottom edge stays put and the top one moves: that is what makes it slide.
  ---@param from integer
  ---@param to fun(): integer
  ---@param ms integer
  ---@param on fun(): boolean
  ---@param after? fun()
  local function slide(from, to, ms, on, after)
    me.task(
      'slide',
      ---@async
      function()
        local start, t = vim.uv.hrtime(), 0
        while t < 1 and on() and alive() do
          t = math.min((vim.uv.hrtime() - start) / 1e6 / ms, 1)
          local eased = 1 - (1 - t) ^ 3
          local height = math.max(1, math.floor(from + (to() - from) * eased + 0.5))
          api.nvim_win_resize(win, -1, height, { anchor = 'bottom' })
          if t < 1 then
            async.sleep(12)
          end
        end
        if after then
          after()
        end
      end
    )
  end

  function self.focus()
    if alive() then
      api.nvim_set_current_win(win)
    end
  end

  function self.finish()
    if self.closed then
      return
    end
    self.closed = true
    queue.close()
    pcall(api.nvim_del_augroup_by_id, augroup)
    if api.nvim_win_is_valid(win) then
      pcall(api.nvim_win_close, win, true)
    end
    if api.nvim_buf_is_valid(buf) then
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
  end

  function self.close()
    if closing or not alive() then
      return
    end
    closing = true
    if api.nvim_get_current_win() == win then
      -- Back to where you were, or to a new window if the drawer is all that is left.
      if not api.nvim_win_is_valid(main) or api.nvim_win_get_tabpage(main) ~= api.nvim_win_get_tabpage(win) then
        main = vim.tbl_filter(function(w)
          return w ~= win and api.nvim_win_get_config(w).relative == ''
        end, api.nvim_tabpage_list_wins(0))[1] or api.nvim_open_win(
          api.nvim_create_buf(true, false),
          false,
          { split = 'above', win = win }
        )
      end
      api.nvim_set_current_win(main)
    end
    slide(
      api.nvim_win_get_height(win),
      function()
        return 1
      end,
      slide_down,
      function()
        return true
      end,
      self.finish
    )
  end

  local function on(event, opts, fn)
    api.nvim_create_autocmd(event, vim.tbl_extend('force', { group = augroup, callback = fn }, opts))
  end
  on('WinClosed', { pattern = tostring(win) }, vim.schedule_wrap(self.finish))
  on('BufWipeout', { buffer = buf }, vim.schedule_wrap(self.finish))
  on('CursorMoved', { buffer = buf }, function()
    if alive() and api.nvim_get_current_win() == win then
      draw_cursor()
    end
  end)
  on('ColorScheme', {}, function()
    require('pep.addons.ui.colors').set()
  end)
  on('VimResized', {}, function()
    if alive() and not closing then
      api.nvim_win_resize(win, -1, full_height(), { anchor = 'bottom' })
      draw()
    end
  end)

  -- Keys -----------------------------------------------------------------------------

  ---@param lhs string
  ---@param desc string
  ---@param fn fun()
  ---@param mode? string
  local function map(lhs, desc, fn, mode)
    vim.keymap.set(mode or 'n', lhs, fn, { buffer = buf, nowait = true, silent = true, desc = 'pep: ' .. desc })
  end

  ---@param by integer
  local function go(by)
    places[tab] = api.nvim_win_get_cursor(win)
    tab = (tab - 1 + by) % #views + 1
    at = {}
    if tab == 2 then
      -- Always at the newest.
      places[tab] = { math.huge, 0 }
    end
    draw()
    spin()
  end
  map('<Tab>', 'next view', function()
    go(1)
  end)
  map('<S-Tab>', 'previous view', function()
    go(-1)
  end)
  map('q', 'close', self.close)

  --- Keys of the Plugins view do nothing in another.
  ---@param lhs string
  ---@param desc string
  ---@param fn fun()
  ---@param mode? string
  local function map_rows(lhs, desc, fn, mode)
    map(lhs, desc, function()
      if tab == 1 then
        fn()
      end
    end, mode)
  end

  map_rows('<Space>', 'select the plugin, or deselect it', function()
    local line = api.nvim_win_get_cursor(win)[1]
    local p = at[line]
    if p then
      selected[p.name] = not selected[p.name] or nil
      -- On to the next, so you can go on pressing it.
      api.nvim_win_set_cursor(win, { math.min(line + 1, api.nvim_buf_line_count(buf)), 0 })
      draw()
    end
  end)
  map_rows('<Space>', 'select these plugins, or deselect them', function()
    local from, to = vim.fn.line('v'), vim.fn.line('.')
    local here, all = {}, true
    for line = math.min(from, to), math.max(from, to) do
      if at[line] then
        here[#here + 1] = at[line].name
        all = all and selected[at[line].name] == true
      end
    end
    for _, name in ipairs(here) do
      selected[name] = not all or nil
    end
    vim.cmd.normal({ vim.keycode('<Esc>'), bang = true })
    draw()
  end, 'x')
  map_rows('a', 'select all plugins, or none', function()
    if next(selected) then
      selected = {}
    else
      for _, p in pairs(at) do
        selected[p.name] = true
      end
    end
    draw()
  end)
  map_rows('<Esc>', 'select none', function()
    selected = {}
    draw()
  end)

  for lhs, sub in pairs({ c = 'check', l = 'load', u = 'update', d = 'del' }) do
    map_rows(lhs, sub, function()
      local names = chosen()
      -- With no names these would be about every plugin.
      if #names > 0 then
        selected = {}
        draw()
        require('pep.command').run({ sub, unpack(names) }, false)
      end
    end)
  end

  -- Last, so what your own `FileType pep` autocmd or ftplugin sets wins: keys and options.
  vim.bo[buf].filetype = 'pep'

  -- On the first plugin, not on the line above them.
  places[1] = { 2, 0 }
  draw()
  spin()
  slide(2, full_height, slide_up, function()
    return not closing
  end)
  return self
end

return M
