-- The status add-on: what pep is doing now, for your statusline. pep sets none of its own.
--   pep.status(opts?)  as text, '' when it is idle
--   pep.progress()     as data
-- While there is work it redraws the bars, so the meter moves.
--
-- It follows Activity, which every kind of work reports, and reads how far each plugin is
-- from its record as it draws: git's percent has no event of its own.

local async = require('pep.async')
local state = require('pep.state')

-- How often the bars are redrawn while there is work, in ms.
local interval = 100

---@class pep.Progress what pep is doing now
---@field kind pep.Activity
---@field done integer how many plugins are through it, or at 100%
---@field total integer how many it is about; 0 while an update still looks for what is new
---@field percent? integer how far all of them are; nil: nothing has said yet
---@field names string[] the plugins at it now

---@class pep.StatusOpts
---@field width? integer cells the meter takes; 0 for none; default 10
---@field hl? string highlight group for the meter; your bar's background stays behind it

---@class pep.Api
---@field status? fun(opts?: pep.StatusOpts): string what pep is doing now, as statusline text
---@field progress? fun(): pep.Progress? the same as data; nil when it is idle

---@class pep.Job one kind of work, for as long as any plugin is at it
---@field names string[] every plugin it is about, in the order they came
---@field has table<string, true> the same, to look up
---@field began table<string, true> those seen at it
---@field ended table<string, true>
---@field framed? boolean an event of its own ends it, not its last plugin

-- Shown first when there are several: what you most likely wait for.
---@type pep.Activity[]
local order = { 'installing', 'updating', 'building', 'deleting', 'checking' }

local function redraw()
  -- An error in your statusline is Neovim's to report: it must not end the redraws.
  pcall(vim.cmd.redrawstatus, { bang = true })
  pcall(vim.cmd.redrawtabline)
end

---@param job pep.Job
---@param name string
local function join(job, name)
  if not job.has[name] then
    job.has[name] = true
    job.names[#job.names + 1] = name
  end
  job.ended[name] = nil
end

--- `name` is at it now.
---@param job pep.Job
---@param name string
local function begin(job, name)
  join(job, name)
  job.began[name] = true
end

--- How far the first of `order` is, when pep does several things.
---@param jobs table<pep.Activity, pep.Job>
---@return pep.Progress?
local function progress(jobs)
  if next(jobs) == nil then
    return nil
  end
  for _, kind in ipairs(order) do
    local job = jobs[kind]
    if job then
      local done, sum, known, names = 0, 0, false, {}
      for _, name in ipairs(job.names) do
        local p = state.plugins[name]
        -- Its record may say it has ended before the event that does has been read.
        if job.ended[name] or (job.began[name] and (not p or p.activity ~= kind)) then
          done, sum, known = done + 1, sum + 100, true
        else
          -- One that waits its turn, for a check's slot say, is not at it yet.
          if p and p.activity == kind then
            names[#names + 1] = name
            known = known or p.percent ~= nil
            sum = sum + (p.percent or 0)
            -- vim.pack says a plugin moved once its whole batch has.
            done = done + (p.percent == 100 and 1 or 0)
          end
        end
      end
      return {
        kind = kind,
        done = done,
        total = #job.names,
        percent = known and math.floor(sum / #job.names) or nil,
        names = names,
      }
    end
  end
end

local eighths = { '▏', '▎', '▍', '▌', '▋', '▊', '▉' }
local frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

--- `width` cells, filled to `percent` by the eighth of a cell.
---@param percent integer
---@param width integer
---@return string
local function meter(percent, width)
  local full, part = math.modf(percent / 100 * width)
  local last = eighths[math.floor(part * 8)] or ''
  return ('█'):rep(full) .. last .. (' '):rep(width - full - (last ~= '' and 1 or 0))
end

--- `p` as statusline text.
---@param p? pep.Progress
---@param opts? pep.StatusOpts
---@return string
local function text(p, opts)
  if not p then
    return ''
  end
  opts = opts or {}
  -- One plugin goes by its name, more by how many are done.
  local what = p.total > 1 and ('%s %d/%d'):format(p.kind, p.done, p.total)
    or p.names[1] and ('%s %s'):format(p.kind, p.names[1])
    or p.kind
  what = what:gsub('%%', '%%%%')
  if not p.percent then
    local frame = math.floor(vim.uv.hrtime() / 1e6 / interval) % #frames + 1
    return ('%s %s'):format(frames[frame], what)
  end
  local width = opts.width or 10
  local bar = width > 0 and meter(p.percent, width) .. ' ' or ''
  if opts.hl and bar ~= '' then
    -- A scope of its own, so what follows is drawn as before; %$ keeps the background.
    bar = ('%%#(%%$%s$%s%%#)'):format(opts.hl, bar)
  end
  return ('%s %s%3d%%%%'):format(what, bar, p.percent)
end

---@async
---@param me pep.Me
return function(me)
  ---@type table<pep.Activity, pep.Job>
  local jobs = {}
  local redrawing = false

  --- Redraw the bars until the work ends, and once more then.
  local function keep_redrawing()
    if redrawing then
      return
    end
    redrawing = true
    me.task(
      'redraw',
      ---@async
      function()
        repeat
          redraw()
          async.sleep(interval)
        until next(jobs) == nil
        redrawing = false
        redraw()
      end
    )
  end

  ---@param kind pep.Activity
  ---@param framed? boolean
  ---@return pep.Job
  local function job_of(kind, framed)
    local job = jobs[kind]
    if not job then
      job = { names = {}, has = {}, began = {}, ended = {} }
      jobs[kind] = job
      keep_redrawing()
    end
    job.framed = job.framed or framed
    return job
  end

  ---@param kind pep.Activity
  ---@param name string
  local function leave(kind, name)
    local job = jobs[kind]
    if not job then
      return
    end
    if job.has[name] then
      job.ended[name] = true
    end
    if not job.framed and vim.tbl_count(job.ended) == #job.names then
      jobs[kind] = nil
    end
  end

  me.offer('progress', function()
    return progress(jobs)
  end)
  me.offer('status', function(opts)
    return text(progress(jobs), opts)
  end)

  local next_event = me.events('Activity', 'Checking', 'Checked', 'Updating', 'Updated')
  -- What was under way before it was turned on.
  for _, p in ipairs(state.list) do
    if p.activity then
      begin(job_of(p.activity), p.name)
    end
  end

  for name, d in next_event do
    if name == 'Activity' then
      if d.from then
        leave(d.from, d.plugin.name)
      end
      if d.to then
        begin(job_of(d.to), d.plugin.name)
      end
    elseif name == 'Checking' then
      -- A check fetches a few at a time: without this its total would grow as it goes.
      local job = job_of('checking', true)
      for _, n in ipairs(d.names) do
        join(job, n)
      end
    elseif name == 'Checked' then
      jobs.checking = nil
    elseif name == 'Updating' then
      -- An update names every plugin it looks at, and few have anything new: those that
      -- do join as they start to move.
      job_of('updating', true)
    elseif name == 'Updated' then
      jobs.updating = nil
    end
  end
end
