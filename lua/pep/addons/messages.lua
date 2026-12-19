-- The messages add-on: what you see of what pep does. Everything pep reports comes here,
-- and everything vim.pack was about to print while it works, caught mid-flight (pep.Said
-- in disk.lua). decide() says what becomes of each; all of it is kept. While something on
-- screen shows what pep does, the ui's drawer say, nothing is printed.
--   pep.messages()   what was kept, oldest first
--   :Pep messages    the same, in a split
--
-- What catches a message only puts it in a queue, so neither pep nor vim.pack ever waits
-- for the screen. This add-on's task reads the queue, from the end of startup on: what
-- came before then is shown as one line, since more of them would ask you to press ENTER.

local async = require('pep.async')
local events = require('pep.events')
local log = require('pep.log')
local state = require('pep.state')

local levels = vim.log.levels

---@class pep.MessagesOpts
---@field level? integer the lowest level shown, default INFO; all levels are kept
---@field progress? boolean show how far installs and updates are; default true
---@field history? integer how many messages are kept; default 1000

---@class pep.Message
---@field time integer os.time()
---@field ms number pep.log's ms(): it orders messages among the debug lines
---@field kind 'report'|'notice'|'progress'|'step' pep told you; vim.pack or git did; how far it is; a step pep took
---@field level integer vim.log.levels
---@field msg string
---@field source string 'pep', 'vim.pack', 'git', 'command', or for a step its event's name
---@field plugin? string the plugin it is about
---@field shown? boolean somebody showed it already
---@field status? 'running'|'success' a progress, from here on
---@field percent? integer
---@field title? string
---@field done? integer
---@field total? integer

---@class pep.Api
---@field messages? fun(): pep.Message[] what pep and vim.pack said this session, oldest first

--- What becomes of a message: shown on its own, on the progress line, or only kept.
---@param m pep.Message
---@param opts pep.MessagesOpts
---@return 'show'|'progress'|'keep'
local function decide(m, opts)
  if events.on_screen() then
    return 'keep'
  elseif m.kind == 'progress' then
    return opts.progress and 'progress' or 'keep'
  elseif m.kind == 'step' or m.shown then
    return 'keep'
  elseif m.kind == 'notice' and m.level < levels.WARN then
    -- pep says the same in its own words once it is done.
    return 'keep'
  end
  return m.level >= opts.level and 'show' or 'keep'
end

---@param n number
---@return string
local function ms(n)
  return n >= 1000 and ('%.2fs'):format(n / 1000) or ('%.1fms'):format(n)
end

local doing = { install = 'installing', update = 'updating', delete = 'deleting' }
local done = { install = 'installed', update = 'updated', delete = 'deleted' }

-- The steps pep takes, each as a line to keep. nil: not one.
---@type table<string, fun(d: table): string?, string?>
local steps = {
  Load = function(d)
    return ('loaded %s by %s in %s'):format(d.plugin.name, d.reason, ms(d.ms.packadd + d.ms.config)), d.plugin.name
  end,
  PackPre = function(d)
    return ('%s %s'):format(doing[d.kind] or d.kind, d.name), d.name
  end,
  Pack = function(d)
    return ('%s %s'):format(done[d.kind] or d.kind, d.name), d.name
  end,
  Build = function(d)
    return d.ok and ('built %s in %s'):format(d.plugin.name, ms(d.ms)) or nil, d.plugin.name
  end,
  Done = function()
    return 'setup is done'
  end,
  Later = function()
    return 'the later queue is empty'
  end,
}

--- An item of the queue as a message.
---@param name string
---@param d table
---@param time integer
---@param elapsed number
---@return pep.Message?
local function message(name, d, time, elapsed)
  if name == 'Report' then
    local shown = d.handled or d.shown
    return {
      time = time,
      ms = elapsed,
      kind = 'report',
      level = d.level,
      msg = d.msg,
      source = d.source or 'pep',
      plugin = d.plugin,
      shown = shown,
    }
  elseif name == 'Said' then
    local plugin = d.name and state.plugins[d.name] and d.name or nil
    return vim.tbl_extend('force', { time = time, ms = elapsed, plugin = plugin }, d)
  elseif name == 'Progress' then
    local count = d.total and (' (%d/%d)'):format(d.done or 0, d.total) or ''
    return {
      time = time,
      ms = elapsed,
      kind = 'progress',
      level = levels.INFO,
      msg = d.title .. count,
      source = 'pep',
      plugin = d.name,
      status = d.status == 'running' and 'running' or 'success',
      percent = d.total and d.total > 0 and math.floor(100 * (d.done or 0) / d.total) or nil,
      title = d.title,
      done = d.done,
      total = d.total,
    }
  end
  local msg, plugin = steps[name](d)
  if not msg then
    return nil
  end
  return { time = time, ms = elapsed, kind = 'step', level = levels.DEBUG, msg = msg, source = name, plugin = plugin }
end

--- `text` on one line that fits the screen's width without a prompt.
---@param text string
---@param tail string kept whole
---@return string
local function one_line(text, tail)
  local line = text:gsub('%s*\n%s*', ' ')
  local room = vim.o.columns - 12 - vim.api.nvim_strwidth(tail)
  if vim.api.nvim_strwidth(line) > room then
    line = vim.fn.strcharpart(line, 0, math.max(room - 1, 1)) .. '…'
  end
  return line .. tail
end

--- Several messages as one: the first of the worst, and how many more there are.
---@param list pep.Message[]
local function show_together(list)
  local worst = list[1]
  for _, m in ipairs(list) do
    worst = m.level > worst.level and m or worst
  end
  local tail = #list > 1 and (' (+%d more, :Pep messages)'):format(#list - 1) or ''
  vim.notify('pep: ' .. one_line(worst.msg, tail), worst.level)
end

---@param m pep.Message
local function show(m)
  vim.notify('pep: ' .. m.msg, m.level)
end

--- The messages in a split, the newest last.
---@param list pep.Message[]
local function open(list)
  local names = { [0] = 'TRACE', 'DEBUG', 'INFO', 'WARN', 'ERROR' }
  local lines = {}
  for _, m in ipairs(list) do
    local from = ('%s  %-5s  %-8s  '):format(os.date('%H:%M:%S', m.time), names[m.level] or '', m.source)
    for i, line in ipairs(vim.split(m.msg, '\n')) do
      lines[#lines + 1] = (i == 1 and from or (' '):rep(#from)) .. line
    end
  end
  vim.cmd.new()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = 'nofile', 'wipe', false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, #lines > 0 and lines or { 'nothing yet' })
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = 'pep-messages'
  vim.cmd.normal({ 'G', bang = true })
end

---@async
---@param me pep.Me
---@param opts pep.MessagesOpts
return function(me, opts)
  opts = vim.tbl_extend('keep', opts, { level = levels.INFO, progress = true, history = 1000 })
  -- The last `history` messages, in a ring: once it is full, the newest takes the place of
  -- the oldest, at `first`, and nothing shifts.
  ---@type pep.Message[]
  local ring = {}
  local first = 1

  ---@param m pep.Message
  local function remember(m)
    if opts.history < 1 then
      return
    elseif #ring < opts.history then
      ring[#ring + 1] = m
    else
      ring[first] = m
      first = first % #ring + 1
    end
  end

  --- What is kept, oldest first.
  ---@return pep.Message[]
  local function kept()
    local res = {}
    for i = 0, #ring - 1 do
      res[#res + 1] = ring[(first - 1 + i) % #ring + 1]
    end
    return res
  end
  -- One queue for all of it, so it is kept in the order it happened.
  local queue = events.stream(vim.list_extend({ 'Progress' }, vim.tbl_keys(steps)))

  -- The progress line --------------------------------------------------------

  local line ---@type integer|string|nil the message it is, while there is one
  local last ---@type string?

  ---@param text string
  ---@param status 'running'|'success'|'cancel'
  ---@param percent? integer
  local function draw(text, status, percent)
    line = vim.api.nvim_echo({ { text } }, false, {
      kind = 'progress',
      source = 'pep',
      title = 'pep',
      status = status,
      percent = percent,
      id = line,
    })
    last = text
    if status ~= 'running' then
      line = nil
    end
  end

  ---@param m pep.Message
  local function advance(m)
    -- The whole only, without the plugin's name: the line would jump.
    local text = m.total and ('%s (%d/%d)'):format(m.title, m.done, m.total) or m.msg
    -- One that ended before it was seen leaves no line.
    if m.status == 'running' or line then
      draw(text, m.status --[[@as 'running']], m.percent)
    end
  end

  -- Reading the queue --------------------------------------------------------

  --- Keep one item, and say what becomes of it.
  ---@param item { [1]: string, [2]: table }
  ---@return pep.Message? m, 'show'|'progress'|'keep'|nil what
  local function keep(item)
    local m = message(item[1], item[2], item[3] or os.time(), item[4] or log.ms())
    if not m then
      return
    end
    -- A progress counts up on one line; only how it ended is worth keeping.
    if m.kind ~= 'progress' or m.status ~= 'running' then
      remember(m)
      if events.has('Message') then
        events.emit('Message', m)
      end
    end
    return m, decide(m, opts)
  end

  --- Deal with everything in the queue now.
  ---@param item? table the one a wait for the queue gave
  ---@param together boolean show what it has as one message
  local function read(item, together)
    local shown, progress = {}, nil
    item = item or queue.take()
    while item do
      local m, what = keep(item)
      if what == 'show' then
        shown[#shown + 1] = m
      elseif what == 'progress' then
        progress = m
      end
      item = queue.take()
    end
    -- Only the latest: nobody sees those between.
    if progress then
      advance(progress)
    elseif line and events.on_screen() then
      -- Something shows it from here on.
      draw('', 'success')
    end
    if together and #shown > 0 then
      show_together(shown)
    elseif not together then
      vim.iter(shown):each(show)
    end
  end

  -- Setup ---------------------------------------------------------------------

  me.defer(function()
    queue.close()
    -- What it caught and has not shown is still yours to see.
    read(nil, vim.v.vim_did_enter == 0)
    if line then
      draw(last or '', 'cancel')
    end
  end)
  for _, name in ipairs({ 'Report', 'Said' }) do
    me.answer(name, function(d)
      queue.push({ name, d, os.time(), log.ms() })
    end)
  end
  me.offer('messages', kept)
  me.command('messages', {
    run = function()
      open(kept())
    end,
  })

  if vim.v.vim_did_enter == 0 then
    async.entered(false)
    async.tick()
    read(nil, true)
  end
  while true do
    read(queue.next(), false)
  end
end
