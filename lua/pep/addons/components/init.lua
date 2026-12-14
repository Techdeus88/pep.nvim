-- The components add-on: pep in your statusline, in parts you place yourself. Each gives its
-- text, '' when it has nothing to say. pep puts none of them anywhere for you.
--   pep.components.status(opts?)     what pep is doing now: `installing 3/12`
--   pep.components.progress(opts?)   how far that is: a meter and a percent
--   pep.components.updates(opts?)    how many plugins have an update: `↑ 3`
--   pep.progress()                   the first two as data, for a look of your own
-- While there is work it redraws the bars, so the meter moves.
--
-- Under `addons`, false leaves one out, and a table gives one its options:
--   components = { updates = false, progress = { width = 6, hl = 'DiagnosticInfo' } }
--
-- It follows Activity, which every kind of work reports, and reads how far each plugin is
-- from its record as it draws: git's percent has no event of its own.

local async = require('pep.async')
local events = require('pep.events')
local state = require('pep.state')

-- How often the bars are redrawn while there is work, in ms.
local interval = 100

---@class pep.Progress what pep is doing now
---@field kind pep.Activity
---@field done integer how many plugins are through it, or at 100%
---@field total integer how many it is about; 0 while an update still looks for what is new
---@field percent? integer how far all of them are; nil: nothing has said yet
---@field names string[] the plugins at it now

---@class pep.ComponentOpts
---@field hl? string highlight group for it; your bar's background stays behind it
---@field width? integer progress: cells the meter takes; 0 for none; default 10
---@field icon? string updates: what stands before the number; default ↑

---@class pep.Components one that is left out is nil
---@field status? fun(opts?: pep.ComponentOpts): string what pep is doing now, as statusline text
---@field progress? fun(opts?: pep.ComponentOpts): string how far that is
---@field updates? fun(opts?: pep.ComponentOpts): string how many plugins have an update

---@class pep.Api
---@field components? pep.Components
---@field progress? fun(): pep.Progress? what pep is doing now, as data; nil when it is idle

---@class pep.Job one kind of work, for as long as any plugin is at it
---@field names string[] every plugin it is about, in the order they came
---@field has table<string, true> the same, to look up
---@field began table<string, true> those seen at it
---@field ended table<string, true>
---@field framed? boolean an event of its own ends it, not its last plugin

-- Shown first when there are several: what you most likely wait for.
---@type pep.Activity[]
local order = { 'installing', 'updating', 'building', 'deleting', 'checking', 'getting' }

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

-- The components there are, each a file of its own here: fn(progress, opts) gives its text.
local names = { 'status', 'progress', 'updates' }

--- The highlight group around a component's text, if it has one. In a scope of its own, so
--- what follows is drawn as before; %$ keeps your bar's background.
---@param text string
---@param hl? string
---@return string
local function paint(text, hl)
  return hl and text ~= '' and ('%%#(%%$%s$%s%%#)'):format(hl, text) or text
end

---@async
---@param me pep.Me
---@param opts table<string, boolean|pep.ComponentOpts>
return function(me, opts)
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

  for name in vim.spairs(opts) do
    if not vim.list_contains(names, name) then
      local msg = 'components: there is no `%s`; there are %s'
      events.report(msg:format(name, table.concat(names, ', ')), vim.log.levels.WARN)
    end
  end
  local components = {} ---@type table<string, fun(o?: pep.ComponentOpts): string>
  for _, name in ipairs(names) do
    if opts[name] ~= false then
      local text = require('pep.addons.components.' .. name)
      local given = opts[name]
      local set = type(given) == 'table' and given or {}
      components[name] = function(o)
        o = vim.tbl_extend('force', set, o or {})
        return paint(text(progress(jobs), o), o.hl)
      end
    end
  end
  me.offer('components', components)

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
