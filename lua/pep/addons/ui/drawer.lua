-- The drawer: a split over the whole width that slides up to half the screen, or as much as
-- the ui's `size` option says, a bar on top with the views and how long startup took, and
-- one view at a time below it.
--
--   <Tab>, <S-Tab>   the next view, the one before     q   close
--   =  +             taller, and back: half the screen, three quarters, all of it. One key,
--                    without Shift and with it
--   <Enter>          open what is under the cursor, or close it: a plugin's details, the
--                    plugins behind a trigger, a group of triggers; in Profile, a plugin's
--                    options, what vim.pack says of it and its spec, or pep's own
--   #                number the rows, to check the counts by: plugins, the triggers of each
--                    group and the plugins behind one, messages. Again: without
--   The cursor rests on plugins, triggers and log lines, and passes by the rest.
--   In Plugins:
--   h  l             show other plugins: all, those loaded, waiting, off, or that load now,
--                    later or by a trigger. What you selected and no longer see is not selected any more
--   gf               go to the spec of the plugin under the cursor, in the window you came
--                    from; the drawer closes
--   On the plugins you selected, or else the one under the cursor:
--   <Space>          select it, or deselect it; in visual mode, all of those
--   a                select all, or none               <Esc>  select none
--   L  load    u  update    c  check for updates    d  delete, after a yes
--   i  get its info from vim.pack: branches, tags, where an update goes (in its details)
--   U  update every plugin    C  check every plugin    I  get the info of every plugin
--
-- Its filetype is `pep`, for keys and options of your own.
--
-- While it is open it listens to pep, and redraws when something happened: many events at
-- once draw once. pep prints nothing meanwhile; warnings and errors you have not read yet
-- are counted on the Logs tab. Closing it ends all of that.

local async = require('pep.async')
local cells = require('pep.addons.ui.cells')
local events = require('pep.events')

local api = vim.api

local M = {}

-- How much of the screen it takes, in steps, and how long it slides, in ms. It opens at the
-- step the ui's `size` option names, in percent.
local sizes, slide_up, slide_down = { 0.5, 0.75, 1 }, 180, 140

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
  'Debug',
  'Phase',
  'Step',
  'Run',
}

-- Those after which vim.pack lists something else.
local changes_disk = { Pack = true, Installed = true, Updated = true, Deleted = true }

local ns = api.nvim_create_namespace('pep.ui')
local cursor_ns = api.nvim_create_namespace('pep.ui.cursor')
local keys_ns = api.nvim_create_namespace('pep.ui.keys')

---@class pep.Drawer
---@field closed boolean
---@field win integer
---@field buf integer
---@field focus fun()
---@field close fun() slide down, then finish
---@field finish fun() gone at once
---@field visible fun(): boolean

--- The heights of a tabpage's windows, to put back once the drawer has had their rows.
---@param tabpage integer
---@return { [1]: integer, [2]: integer }[] windows with their height, in order
local function heights(tabpage)
  local list = {}
  for _, w in ipairs(api.nvim_tabpage_list_wins(tabpage)) do
    if api.nvim_win_get_config(w).relative == '' then
      list[#list + 1] = { w, api.nvim_win_get_height(w) }
    end
  end
  return list
end

--- Give them back, if these are still the windows there are.
---@param tabpage integer
---@param before { [1]: integer, [2]: integer }[]
local function restore(tabpage, before)
  if not api.nvim_tabpage_is_valid(tabpage) then
    return
  end
  local now = heights(tabpage)
  for i = 1, math.max(#now, #before) do
    if not (now[i] and before[i] and now[i][1] == before[i][1]) then
      return
    end
  end
  -- Twice, as winrestcmd() does: a window gets its rows from those beside it.
  for _ = 1, 2 do
    for _, item in ipairs(before) do
      api.nvim_win_set_height(item[1], item[2])
    end
  end
end

--- Open it. Its tasks are the add-on's, so they end with that.
---@param me pep.Me
---@param enter boolean go to it
---@param spans pep.ui.Span[] what ran, for the Profile view; it grows
---@param percent? 50|75|100 how much of the screen it opens at, in percent; default 50
---@return pep.Drawer
function M.open(me, enter, spans, percent)
  require('pep.addons.ui.colors').set()
  local views = {
    require('pep.addons.ui.plugins'),
    require('pep.addons.ui.triggers'),
    require('pep.addons.ui.profile'),
    require('pep.addons.ui.logs'),
  }
  local tab = 1
  local numbers = false -- whether rows have their number
  local filter = 1 -- which of the Plugins view's filters is on
  local selected = {} ---@type table<string, true> by name
  local at = {} ---@type table<integer, pep.Row> line -> the row on it
  local opened = {} ---@type table<string, boolean> row -> whether <Enter> opened or closed it
  local first = {} ---@type pep.Row for places: the first row there is
  local places = {} ---@type table<integer, pep.Row> view -> the row its cursor goes to
  local closing = false
  local size = 1 -- which of `sizes` it has
  for i, part in ipairs(sizes) do
    if part * 100 == percent then
      size = i
    end
  end
  local unread = { warnings = 0, errors = 0 }

  local main = api.nvim_get_current_win()
  local tabpage, screen = api.nvim_get_current_tabpage(), vim.o.lines
  local before = heights(tabpage)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  pcall(api.nvim_buf_set_name, buf, 'pep://drawer')
  -- win = -1 splits the whole screen. Two rows to begin with: the bar needs one.
  local win = api.nvim_open_win(buf, enter, { split = 'below', win = -1, height = 2 })
  for name, value in pairs({
    colorcolumn = '',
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

  --- Whether you can see it: it is not on its way out, nor in another tabpage.
  ---@return boolean
  function self.visible()
    return not closing and alive() and api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage()
  end

  --- Count what you would want to know of, unless you are looking at it.
  ---@param item { [1]: string, [2]: table }
  local function note(item)
    -- The messages add-on tells of each report again, and of what vim.pack said.
    local level = item[1] == (require('pep').messages and 'Message' or 'Report') and item[2].level or 0
    if views[tab].tail or level < vim.log.levels.WARN then
      return
    end
    local kind = level >= vim.log.levels.ERROR and 'errors' or 'warnings'
    unread[kind] = unread[kind] + 1
  end

  -- Drawing --------------------------------------------------------------------

  --- The names of what an action is about, in the order they show.
  ---@return string[]
  local function chosen()
    local names = {}
    if next(selected) then
      for _, row in ipairs(at) do
        if row.head and selected[row.plugin.name] then
          names[#names + 1] = row.plugin.name
        end
      end
    else
      local row = at[api.nvim_win_get_cursor(win)[1]]
      names[1] = row and row.plugin and row.plugin.name
    end
    return names
  end

  ---@return { [1]: string, [2]: string }[]
  local function hints()
    if tab ~= 1 then
      local rest = { { 'tab', 'views' }, { 'q', 'close' }, { '=/+', 'size' } }
      if views[tab].numbered then
        table.insert(rest, 1, { '#', 'number' })
      end
      return views[tab].tail and rest or vim.list_extend({ { '<enter>', 'open or close' } }, rest)
    end
    return {
      { '<space>', 'select' },
      { '<enter>', 'details' },
      { 'L', 'load' },
      { 'u/U', 'update' },
      { 'c/C', 'check' },
      { 'i/I', 'get' },
      { 'd', 'delete' },
      { 'gf', 'spec' },
      { 'a', next(selected) and 'none' or 'all' },
      { '#', 'number' },
      { 'tab', 'views' },
      { 'q', 'close' },
      { '=/+', 'size' },
    }
  end

  --- As many of the keys as fit, and whether that is all of them.
  ---@param room integer
  ---@return { [1]: string, [2]: string? }[] parts, boolean all
  local function keys(room)
    local parts = {}
    for _, hint in ipairs(hints()) do
      local w = api.nvim_strwidth(hint[1] .. hint[2]) + 3
      if w > room then
        return parts, false
      end
      room = room - w
      parts[#parts + 1] = { ' ' .. hint[1], 'PepKey' }
      parts[#parts + 1] = { ' ' .. hint[2] .. ' ', 'PepBar' }
    end
    return parts, true
  end

  --- The bar: the views, the keys, and how long startup took. In a window too narrow for
  --- the keys they are left out, and go on a line of their own below it (draw_keys).
  ---@return boolean fit whether the keys are on it
  local function draw_bar()
    local left = { { ' ✦ pep ', 'PepBrand' } }
    for i, view in ipairs(views) do
      local n = view.count()
      left[#left + 1] =
        { (' %s%s '):format(view.name, n > 0 and ' ' .. n or ''), i == tab and 'PepTabActive' or 'PepTab' }
      if view.tail then
        for kind, look in vim.spairs({ errors = { '✗', 'PepAlert' }, warnings = { '▲', 'PepKey' } }) do
          if unread[kind] > 0 then
            left[#left + 1] = { ('%s%d '):format(look[1], unread[kind]), look[2] }
          end
        end
      end
    end
    local picked = vim.tbl_count(selected)
    if tab == 1 then
      -- Always this wide, so the keys stay where they are as you select.
      left[#left + 1] = { cells.fit(picked > 0 and ('  ✓ %d selected'):format(picked) or '', 15), 'PepKey' }
    end
    local startup = require('pep').base_stats().startup_ms
    local right = { { ('  ↯ startup %s '):format(views[1].ms(startup)), 'PepStartup' } }
    local room = api.nvim_win_get_width(win) - cells.width(left) - cells.width(right) - 1
    local middle, fit = keys(room)
    middle = fit and middle or {}
    local text = {}
    for _, parts in ipairs({ left, { { '%=' } }, middle, right }) do
      for _, part in ipairs(parts) do
        text[#text + 1] = part[2] and ('%%#%s#%s'):format(part[2], (part[1]:gsub('%%', '%%%%'))) or part[1]
      end
    end
    vim.wo[win].winbar = table.concat(text)
    return fit
  end

  local own_line = false -- whether the keys are on the buffer's first line

  --- Keep the line with the keys at the top as you scroll: over the first line in view,
  --- which the cursor never reaches, with 'scrolloff' at 1.
  local function draw_keys()
    api.nvim_buf_clear_namespace(buf, keys_ns, 0, -1)
    local top = vim.fn.line('w0', win)
    if not own_line or top == 1 then
      return
    end
    local width = api.nvim_win_get_width(win)
    local parts = keys(width)
    parts[#parts + 1] = { (' '):rep(width - cells.width(parts)), 'PepBar' }
    api.nvim_buf_set_extmark(buf, keys_ns, top - 1, 0, {
      virt_text = parts,
      virt_text_win_col = 0,
      priority = 300,
    })
  end

  --- Whether the cursor may rest on a line: a plugin, a trigger, a group of those, or a
  --- line of the log. Not the keys, the counts, a blank, or the details of a plugin.
  ---@param line integer
  ---@return boolean
  local function rests(line)
    local row = at[line]
    return row ~= nil and not row.skip and (row.id ~= nil or views[tab].tail == true)
  end

  --- The line to rest on, for a cursor that came to `line` from `from`: the one above it,
  --- or the one below where that would be no step forward, or there is none above.
  ---@param line integer
  ---@param from integer
  ---@return integer? line nil with nothing to rest on
  local function nearest(line, from)
    if rests(line) then
      return line
    end
    ---@param by integer
    ---@return integer?
    local function look(by)
      local i = line + by
      while at[i] and not rests(i) do
        i = i + by
      end
      return at[i] and i or nil
    end
    local above, below = look(-1), look(1)
    if above and not (below and line > from and above <= from) then
      return above
    end
    return below
  end

  local rested = 1 -- the line the cursor was on last
  -- Whether the cursor goes where the view says (row.follow): until you move it, and again
  -- once there is something new to follow (a new batch).
  local follow, following, followed = true, nil, nil ---@type boolean, integer?, integer? now, last

  --- Have the cursor rest where it may, after it moved.
  local function settle()
    local line, col = unpack(api.nvim_win_get_cursor(win))
    local to = nearest(line, rested)
    if not to then
      return
    elseif to ~= line then
      api.nvim_win_set_cursor(win, { to, col })
    end
    rested = to
    -- On the first there is, what is above it is in view as well.
    if to == nearest(1, 1) then
      api.nvim_win_call(win, function()
        if to < vim.fn.winheight(win) and vim.fn.line('w0') > 1 then
          vim.fn.winrestview({ topline = 1 })
        end
      end)
    end
  end

  --- Mark the row under the cursor.
  local function draw_cursor()
    api.nvim_buf_clear_namespace(buf, cursor_ns, 0, -1)
    local line = api.nvim_win_get_cursor(win)[1]
    if not rests(line) then
      return
    end
    api.nvim_buf_set_extmark(buf, cursor_ns, line - 1, 0, {
      line_hl_group = 'PepRowCursor',
      virt_text = { { '▌', 'PepCursorEdge' } },
      virt_text_pos = 'overlay',
      priority = 200,
    })
  end

  local draw ---@type fun()

  local called = {} ---@type table<string, pep.At|false> "name commit" -> what git calls that, false until it says

  --- What a plugin's commit is called. Asked once for each commit; until then, nil.
  ---@param p pep.Plugin
  ---@return pep.At?
  local function commit_names(p)
    local rev = not p.dir and p.path and not p.deleted and require('pep.disk').rev(p)
    if not rev then
      return { tags = {} }
    end
    local key = p.name .. ' ' .. rev
    if called[key] == nil then
      called[key] = false
      me.task(
        'names of ' .. p.name,
        ---@async
        function()
          local names = require('pep.git').at(p.path, p.version)
          async.main()
          called[key] = names
          draw()
        end
      )
    end
    return called[key] or nil
  end

  -- What vim.pack lists, by name, and whether it is being asked. Asked again once what pep
  -- does may have changed it.
  local listed, asking ---@type table<string, vim.pack.PlugData>?, boolean?

  --- What vim.pack lists of a plugin, without git: false for nothing, nil until it says.
  ---@param name string
  ---@return vim.pack.PlugData|false?
  local function pack_data(name)
    if not listed and not asking and require('pep.disk').idle() then
      asking = true
      me.task(
        'list',
        ---@async
        function()
          local ok, list = require('pep.disk').quiet(vim.pack.get, nil, { info = false })
          async.main()
          asking, listed = false, {}
          for _, d in ipairs(ok and list or {}) do
            listed[d.spec.name] = d
          end
          draw()
        end
      )
    end
    return listed and (listed[name] or false)
  end

  function draw()
    if not alive() then
      return
    end
    local cursor = api.nvim_win_get_cursor(win)
    local was, last = at[cursor[1]], api.nvim_buf_line_count(buf)
    -- Not where the last draw put it: you moved it, and it stays with you.
    follow = follow and cursor[1] == rested
    local width = api.nvim_win_get_width(win)
    -- The numbers get a column of their own before the rows.
    local digits = numbers and views[tab].numbered and math.max(2, #tostring(views[tab].count())) or nil
    local rows = views[tab].rows({
      width = width - (digits and digits + 1 or 0),
      selected = selected,
      filter = filter,
      open = opened,
      at = commit_names,
      spans = spans,
      pack = pack_data,
    })
    if tab == 1 and next(selected) then
      -- Keys act on what you see: one the filter leaves out, or that left it, is let go.
      local seen = {}
      for _, row in ipairs(rows) do
        if row.head then
          seen[row.plugin.name] = selected[row.plugin.name]
        end
      end
      selected = seen
    end
    if digits then
      for _, row in ipairs(rows) do
        digits = math.max(digits, #tostring(row.n or ''))
      end
      for _, row in ipairs(rows) do
        table.insert(row, 1, { ' ' .. cells.fit(tostring(row.n or ''), digits, true), 'PepDim' })
      end
    end
    own_line = not draw_bar()
    if own_line then
      local row = keys(width) ---@type pep.Row
      row.hl, row.skip = 'PepBarLine', true
      table.insert(rows, 1, row)
    end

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
      lines[i], at[i] = text, row
      if row.hl then
        marks[#marks + 1] = { i - 1, 0, { line_hl_group = row.hl, priority = 100 } }
      end
      if row.head and selected[row.plugin.name] then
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

    -- The cursor stays on its row, or goes to the one that closed over it; in the log, at
    -- the end when it was there.
    local line = math.min(cursor[1], #lines)
    if places[tab] then
      was, places[tab] = places[tab], nil
      line = views[tab].tail and #lines or line
    elseif views[tab].tail and cursor[1] == last then
      line = #lines
    end
    local over ---@type integer?
    for i, row in ipairs(was and was.id and at or {}) do
      if row.id == was.id then
        line, over = i, nil
        break
      end
      over = row.id == was.fold and i or over
    end
    line = over or line
    local lead ---@type integer?
    for i, row in ipairs(at) do
      if row.follow then
        lead = i
        break
      end
    end
    local back = false
    if tab == 1 then
      -- Over while it still followed: the view as it is now, from its top.
      back = follow and following ~= nil and lead == nil
      -- Something new to follow follows again, whatever you did before it.
      local now = lead and at[lead].follow
      follow = follow or (now ~= nil and now ~= followed)
      following, followed = now, now or followed
    end
    if lead and follow then
      line, was = lead, nil
    elseif back then
      was = first
    end
    -- Not on the lines above the first row.
    if was == first then
      for i, row in ipairs(at) do
        if row.id then
          line = i
          break
        end
      end
    end
    line = nearest(line, line) or line
    rested = line
    api.nvim_win_set_cursor(win, { line, 0 })
    -- Back at the top, or following what fits in view from there: the view stays put.
    if back or (lead and follow and line <= api.nvim_win_get_height(win)) then
      api.nvim_win_call(win, function()
        if vim.fn.line('w0') > 1 then
          vim.fn.winrestview({ topline = 1 })
        end
      end)
    end
    draw_cursor()
    draw_keys()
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
      while true do
        local item = queue.next()
        if not item or not alive() then
          return
        end
        while item do
          note(item)
          if changes_disk[item[1]] then
            listed = nil
          end
          item = queue.take()
        end
        draw()
        spin()
        async.sleep(30)
      end
    end
  )

  -- The window ---------------------------------------------------------------------

  --- The rows its size comes to. At most what the windows above can spare: Neovim keeps
  --- 'winminheight' rows of each.
  local function full_height()
    return math.max(2, math.floor((vim.o.lines - vim.o.cmdheight) * sizes[size]))
  end

  --- Resize it, its bottom edge where it was. 'splitkeep' may move the cursor and scroll
  --- the rows as it does: they stay as they were, or go to the top, as far as the cursor
  --- stays in view; and with more room than rows below them, they come down to fill it.
  ---@param height integer
  ---@param top? boolean
  local function resize(height, top)
    api.nvim_win_call(win, function()
      local view = vim.fn.winsaveview()
      api.nvim_win_resize(win, -1, height, { anchor = 'bottom' })
      local rows = vim.fn.winheight(win)
      if top and view.lnum < rows then
        view.topline = 1
      end
      view.topline = math.min(view.topline, math.max(1, api.nvim_buf_line_count(buf) - rows + 1))
      vim.fn.winrestview(view)
    end)
    draw_keys()
  end

  local slides = 0

  --- The bottom edge stays put and the top one moves: that is what makes it slide. One that
  --- starts takes over from the one under way.
  ---@param from integer
  ---@param to fun(): integer
  ---@param ms integer
  ---@param top? boolean keep the rows at the top
  ---@param after? fun()
  local function slide(from, to, ms, top, after)
    slides = slides + 1
    local mine = slides
    me.task(
      'slide',
      ---@async
      function()
        local start, t = vim.uv.hrtime(), 0
        while t < 1 and mine == slides and alive() do
          t = math.min((vim.uv.hrtime() - start) / 1e6 / ms, 1)
          local eased = 1 - (1 - t) ^ 3
          local height = math.max(1, math.floor(from + (to() - from) * eased + 0.5))
          resize(height, top)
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
    if vim.o.lines == screen then
      restore(tabpage, before)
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
    slide(api.nvim_win_get_height(win), function()
      return 1
    end, slide_down, false, self.finish)
  end

  local function on(event, opts, fn)
    api.nvim_create_autocmd(event, vim.tbl_extend('force', { group = augroup, callback = fn }, opts))
  end
  on('WinClosed', { pattern = tostring(win) }, vim.schedule_wrap(self.finish))
  on('BufWipeout', { buffer = buf }, vim.schedule_wrap(self.finish))
  on('CursorMoved', { buffer = buf }, function()
    if alive() and api.nvim_get_current_win() == win then
      -- Not where a draw put it: you moved it.
      follow = follow and api.nvim_win_get_cursor(win)[1] == rested
      settle()
      draw_cursor()
    end
  end)
  -- Its pattern is only the first window that changed, and the one above is before this one.
  on('WinScrolled', {}, function()
    if alive() and vim.v.event[tostring(win)] then
      draw_keys()
    end
  end)
  on('ColorScheme', {}, function()
    require('pep.addons.ui.colors').set()
  end)
  on('VimResized', {}, function()
    if alive() and not closing then
      resize(full_height())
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
    places[tab] = at[api.nvim_win_get_cursor(win)[1]] or first
    tab = (tab - 1 + by) % #views + 1
    at = {}
    places[tab] = places[tab] or first
    if views[tab].tail then
      unread = { warnings = 0, errors = 0 }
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

  map('#', 'number the rows, or not', function()
    if views[tab].numbered then
      numbers = not numbers
      draw()
    end
  end)

  ---@param by integer
  local function grow(by)
    local to = math.min(math.max(size + by, 1), #sizes)
    if to ~= size and not closing then
      size = to
      slide(api.nvim_win_get_height(win), full_height, by > 0 and slide_up or slide_down)
    end
  end
  map('=', 'taller', function()
    grow(1)
  end)
  map('+', 'less tall', function()
    grow(-1)
  end)

  map('<CR>', 'open what is under the cursor, or close it', function()
    local row = at[api.nvim_win_get_cursor(win)[1]]
    if row and row.fold then
      opened[row.fold] = not row.open
      draw()
      -- Scroll to what it opened, as far as the row itself stays in view.
      local line = api.nvim_win_get_cursor(win)[1]
      local last = line
      while at[last + 1] and vim.startswith(at[last + 1].id or '', row.fold .. '/') do
        last = last + 1
      end
      if last > vim.fn.line('w$', win) then
        local top = math.min(last - vim.fn.winheight(win) + 1, line - 1)
        api.nvim_win_call(win, function()
          vim.fn.winrestview({ topline = math.max(top, 1) })
        end)
        draw_keys()
      end
    end
  end)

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

  for lhs, by in pairs({ h = -1, l = 1 }) do
    map(lhs, by > 0 and 'show the next of the filters' or 'show the one before', function()
      if tab ~= 1 then
        -- Left and right, as anywhere.
        return vim.cmd.normal({ vim.v.count1 .. lhs, bang = true })
      end
      filter = (filter - 1 + by) % #views[1].filters + 1
      places[1] = first
      draw()
      api.nvim_win_call(win, function()
        vim.fn.winrestview({ topline = 1 })
      end)
      draw_keys()
    end)
  end

  map_rows('<Space>', 'select the plugin, or deselect it', function()
    local line = api.nvim_win_get_cursor(win)[1]
    local p = at[line] and at[line].plugin
    if p then
      selected[p.name] = not selected[p.name] or nil
      -- On to the next, so you can go on pressing it.
      for i = line + 1, #at do
        if at[i].head then
          api.nvim_win_set_cursor(win, { i, 0 })
          break
        end
      end
      draw()
    end
  end)
  map_rows('<Space>', 'select these plugins, or deselect them', function()
    local from, to = vim.fn.line('v'), vim.fn.line('.')
    local here, all = {}, true
    for line = math.min(from, to), math.max(from, to) do
      local p = at[line] and at[line].plugin
      if p then
        here[#here + 1] = p.name
        all = all and selected[p.name] == true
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
      for _, row in ipairs(at) do
        if row.head then
          selected[row.plugin.name] = true
        end
      end
    end
    draw()
  end)
  map_rows('<Esc>', 'select none', function()
    selected = {}
    draw()
  end)

  map_rows('gf', 'go to its spec', function()
    local row = at[api.nvim_win_get_cursor(win)[1]]
    local p = row and row.plugin
    if not p then
      return
    end
    local file = p.origin and vim.fs.abspath(p.origin.file)
    if not file or not vim.uv.fs_stat(file) then
      local msg = ('`%s`: there is no file with its spec'):format(p.name)
      return events.report(msg, vim.log.levels.WARN, p.name)
    end
    self.close()
    require('pep.addons.ui.goto').open(p, file)
  end)

  for lhs, sub in pairs({ c = 'check', i = 'get', L = 'load', u = 'update', d = 'del' }) do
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

  -- With no names they are about every plugin.
  for lhs, sub in pairs({ C = 'check', I = 'get', U = 'update' }) do
    map_rows(lhs, sub .. ' every plugin', function()
      require('pep.command').run({ sub }, false)
    end)
  end

  -- Last, so what your own `FileType pep` autocmd or ftplugin sets wins: keys and options.
  vim.bo[buf].filetype = 'pep'

  places[1] = first
  draw()
  spin()
  slide(2, full_height, slide_up, true)
  return self
end

return M
