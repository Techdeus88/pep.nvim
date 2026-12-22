-- The Profile view: a waterfall of startup, then of each time something loaded after it.
--   ▾ Startup                    96.4ms  0         20ms      40ms      60ms      80ms
--     · before pep               31.0ms  ━━━━━━━━━━━━━━━━
--   ▸ ✦ pep.nvim                  6.2ms                  ━━╸  ┊         ━╸
--     specs                       2.1ms                  ━━   ┊         ┊
--   ▾ now 1                       4.0ms                  ┊    ━━━━      ┊
--     ▸ ● flash.nvim              3.4ms                  ┊    ━━━╸      ┊
-- A bar is when it ran and how long, its colors the parts of a load: init, packadd, opts,
-- config, after. ƒ is a function you gave pep.now() or pep.later(). Below each of pep's phases
-- is what ran in it: init hooks under init, what loads at startup under now. What ran after
-- startup has an axis of its own for each time.
--
-- Open, a plugin shows what it was given beside its own defaults, what vim.pack says of it,
-- and its spec; pep's row shows the same of pep.

local cells = require('pep.addons.ui.cells')
local plugins = require('pep.addons.ui.plugins')
local timeline = require('pep.addons.ui.timeline')
local values = require('pep.addons.ui.values')

local M = { name = 'Profile' }

-- The parts of a load, in the order they run.
local parts = { 'init', 'packadd', 'opts', 'config', 'after' }

---@type table<string, string>
local looks = {
  init = 'PepSpanInit',
  packadd = 'PepSpanPackadd',
  opts = 'PepSpanOpts',
  config = 'PepSpanConfig',
  after = 'PepSpanAfter',
}

---@param s pep.ui.Span
---@return string
local function color(s)
  if not s.ok then
    return 'PepFailed'
  end
  return s.kind == 'step' and looks[s.name] or s.kind == 'run' and 'PepSpanRun' or 'PepSpanPep'
end

-- Details -------------------------------------------------------------------------

---@class pep.ui.Sheet the rows below an open one
---@field rows pep.Row[]
---@field id string the row's they hang from
---@field ctx pep.Ctx
---@field lines table<string, integer> how many each part has so far
local Sheet = {}
Sheet.__index = Sheet

---@param id string
---@param ctx pep.Ctx
---@return pep.ui.Sheet
local function new_sheet(id, ctx)
  return setmetatable({ rows = {}, id = id, ctx = ctx, lines = {} }, Sheet)
end

--- A line of it, for the cursor to rest on, so you can read down one longer than the window.
---@param fold string what <Enter> closes there
---@return pep.Row
function Sheet:line(fold)
  -- Counted by part, so a line keeps its id as a part above it opens or closes.
  local n = (self.lines[fold] or 0) + 1
  self.lines[fold] = n
  ---@type pep.Row
  local row = { id = ('%s/%d'):format(fold, n), fold = fold, open = true, { '     │ ', 'PepTrack' } }
  self.rows[#self.rows + 1] = row
  return row
end

--- Add to a row what fits on it.
---@param row pep.Row
---@param ... { [1]: string, [2]: string? }
function Sheet:put(row, ...)
  vim.list_extend(row, cells.clip({ ... }, self.ctx.width - cells.width(row) - 1))
end

--- A heading that <Enter> opens and closes.
---@param name string
---@param said string
---@param closed? boolean it is, until you open it
---@return string? id of the section, when it is open
function Sheet:section(name, said, closed)
  local id = self.id .. '/' .. name
  local open = self.ctx.open[id]
  if open == nil then
    open = not closed
  end
  local row = self:line(id)
  row.id, row.open = id, open
  self:put(row, { open and '▾ ' or '▸ ', 'PepSection' }, { name, 'PepSection' }, { '  ' .. said, 'PepDim' })
  return open and id or nil
end

--- A table's fields under an open section.
---@param section string
---@param t table
---@param order string[] the fields that come first
function Sheet:fields(section, t, order)
  local seen, names = {}, {}
  for _, name in ipairs(order) do
    seen[name] = true
    names[#names + 1] = t[name] ~= nil and name or nil
  end
  for name in vim.spairs(t) do
    if not seen[name] then
      names[#names + 1] = name
    end
  end
  for _, name in ipairs(names) do
    for i, text in ipairs(values.lines(name, t[name], self.ctx.width - 11)) do
      local row = self:line(section)
      local key, rest = text:match('^([%w_]+ = )(.*)$')
      if i == 1 and key then
        self:put(row, { '  ' .. key, 'PepNameWaiting' }, { rest, 'PepText' })
      else
        self:put(row, { '  ' .. text, 'PepText' })
      end
    end
  end
end

local hows = {
  changed = { '~', 'PepUpdate', 'changed' },
  same = { '=', 'PepOff', 'same as the default' },
  new = { '+', 'PepCommit', 'not in its defaults' },
  given = { '·', 'PepText', 'given' },
  kept = { ' ', 'PepOff', 'kept' },
}

--- Options beside the defaults they change.
---@param said string what got them
---@param list pep.ui.Opt[]
---@param where? string where the defaults are from; nil when they are not known
function Sheet:opts(said, list, where)
  local n, kept = {}, {} ---@type table<string, integer>, pep.ui.Opt[]
  local yours = {} ---@type pep.ui.Opt[]
  for _, o in ipairs(list) do
    n[o.how] = (n[o.how] or 0) + 1
    table.insert(o.how == 'kept' and kept or yours, o)
  end
  local told = { said }
  for _, how in ipairs({ 'changed', 'new', 'same', 'given' }) do
    if n[how] then
      told[#told + 1] = ('%d %s'):format(n[how], hows[how][3])
    end
  end
  if not where then
    told[#told + 1] = 'its defaults are not known'
  end
  local section = self:section('opts', table.concat(told, ' · '))
  if not section then
    return
  end

  ---@param fold string
  ---@param o pep.ui.Opt
  ---@param wide integer what the names get
  local function option(fold, o, wide)
    local look, row = hows[o.how], self:line(fold)
    self:put(row, { '  ' .. look[1] .. ' ', look[2] }, { cells.fit(o.path, wide), 'PepNameWaiting' }, { ' ' })
    if o.how == 'changed' then
      -- Half of the room for each.
      local room = self.ctx.width - cells.width(row) - 12
      local mine = values.one(o.value)
      local w = math.min(vim.api.nvim_strwidth(mine), math.max(math.floor(room / 2), 8))
      self:put(row, { cells.fit(mine, w), look[2] }, { '  default ', 'PepDim' }, { values.one(o.default), 'PepText' })
    else
      self:put(row, { values.one(o.how == 'kept' and o.default or o.value), o.how == 'new' and look[2] or 'PepText' })
    end
  end
  ---@param fold string
  ---@param these pep.ui.Opt[]
  local function all(fold, these)
    local wide = 0
    for _, o in ipairs(these) do
      wide = math.max(wide, vim.api.nvim_strwidth(o.path))
    end
    for _, o in ipairs(these) do
      option(fold, o, math.min(wide, math.max(12, math.floor(self.ctx.width * 0.3))))
    end
  end
  all(section, yours)
  if #kept > 0 then
    local rest = self:section('defaults', ('%d more, as they are · %s'):format(#kept, where), true)
    if rest then
      all(rest, kept)
    end
  end
end

--- What vim.pack says of a plugin.
---@param name string
---@param got? vim.pack.PlugData all of it, when a get asked for that
---@param none? string why it has nothing to say
function Sheet:pack(name, got, none)
  local data, said = got, none ---@type vim.pack.PlugData|false?, string?
  if not data and not none then
    data = self.ctx.pack(name)
    said = data == nil and 'busy: it tells once it is done' or data == false and 'it does not have this one' or nil
  end
  said = said or 'what vim.pack.get() returns'
  if data and data.rev_to == nil and data.branches == nil then
    said = said .. ' · i in Plugins gets its branches, tags and target too'
  end
  local section = self:section('vim.pack', said)
  if section and data then
    self:fields(section, data, { 'active', 'path', 'rev', 'rev_to', 'branches', 'tags', 'spec', 'manifest' })
  end
end

---@param path string
---@return string
local function short(path)
  return vim.fn.fnamemodify(path, ':~')
end

local folders = {} ---@type table<string, string[]> a plugin's path -> the modules in its lua/

--- The modules a plugin keeps its options in: the one whose setup() pep called, else those
--- of its that are loaded.
---@param p pep.Plugin
---@return string[]
local function modules(p)
  local main = p.main_used or p.data.main
  if main or not p.path then
    return { main }
  end
  if not folders[p.path] then
    local list = {}
    for entry in vim.fs.dir(vim.fs.joinpath(p.path, 'lua')) do
      list[#list + 1] = entry:gsub('%.lua$', '')
    end
    folders[p.path] = list
  end
  return folders[p.path]
end

--- What a plugin was given, beside its defaults.
---@param sheet pep.ui.Sheet
---@param p pep.Plugin
---@param before? table the opts of its spec, from before it had them
local function given(sheet, p, before)
  local opts, d = before or p.opts_used, p.data ---@type table?, pep.Data
  if p.state ~= 'loaded' and opts == nil then
    opts = type(d.opts) == 'table' and d.opts or nil
  end
  if opts == nil then
    if type(d.config) == 'function' then
      sheet:section('opts', 'none in its spec: its config function sets it up')
      return
    elseif not p.main_used then
      sheet:section('opts', 'none, and no setup() was called')
      return
    end
  end
  opts = opts or {}
  local defaults, where = values.defaults(modules(p), opts)
  local said = p.state ~= 'loaded' and 'for when it loads'
    or p.main_used and ('given to %s.setup()'):format(p.main_used)
    or type(d.config) == 'function' and 'given to its config function'
    or 'not used: no setup() was called'
  sheet:opts(said, values.compare(opts, defaults), where)
end

local spec_fields = { 'src', 'name', 'version', 'dir', 'enabled', 'cond', 'load', 'event', 'ft', 'cmd', 'keys' }
vim.list_extend(spec_fields, { 'deps', 'build', 'init', 'main', 'opts', 'config', 'after' })

--- The rows below an open plugin.
---@param p pep.Plugin
---@param spans pep.ui.Span[] the parts of its load
---@param id string
---@param ctx pep.Ctx
---@return pep.Row[]
local function plugin_sheet(p, spans, id, ctx)
  local sheet = new_sheet(id, ctx)
  if p.state == 'failed' then
    sheet:put(sheet:line(id), { (p.err or 'it did not say why'):match('[^\n]*'), 'PepFailed' })
  end
  local row = sheet:line(id)
  local before ---@type table?
  for _, s in ipairs(spans) do
    before = s.opts or before
    sheet:put(
      row,
      { '━ ', color(s) },
      { s.name, s.ok and 'PepNameWaiting' or 'PepFailed' },
      { (' %s   '):format(plugins.ms((s.to - s.from) / 1e6)), 'PepDim' }
    )
  end
  if p.state == 'loaded' then
    local why = p.reason == 'command' and ':Pep load' or p.reason or '?'
    sheet:put(row, { ('loaded #%d by '):format(p.order or 0), 'PepDim' }, { why, 'PepText' })
  end

  given(sheet, p, before)
  sheet:pack(p.name, p.got, p.dir and 'a local folder: vim.pack does not have it' or nil)

  local o = p.origin
  local where = o and short(o.file) .. (o.index and (' (spec %d)'):format(o.index) or '')
    or 'pep cannot tell from where'
  local section = sheet:section('spec', where)
  if section then
    local spec = vim.tbl_extend('force', {}, p.data, { src = p.src, name = p.name, version = p.version, opts = before })
    sheet:fields(section, spec, spec_fields)
  end
  return sheet.rows
end

--- The rows below pep's own.
---@param id string
---@param ctx pep.Ctx
---@return pep.Row[]
local function pep_sheet(id, ctx)
  local pep, own = require('pep'), require('pep.own')
  local sheet = new_sheet(id, ctx)
  local opts = vim.tbl_extend('force', {}, pep.opts or {})
  if type(opts.specs) == 'table' and #opts.specs > 0 then
    -- Your plugins: each has its own row for that.
    local n = #opts.specs
    opts.specs = ('%d %s'):format(n, n == 1 and 'entry' or 'entries')
  end
  local list = values.compare(opts, pep.default_opts)
  for _, opt in ipairs(list) do
    -- setup() filled in those that are the same; one with no default is an option all the same.
    opt.how = opt.how == 'same' and 'kept' or opt.how == 'new' and 'changed' or opt.how
  end
  sheet:opts('given to pep.setup()', list, 'pep.default_opts')

  local p = own.plugin()
  -- Run from a checkout of yours, it is a `dir` plugin: vim.pack does not have it.
  local name = p and not p.dir and p.name or nil
  sheet:pack(name or '', nil, not name and 'it does not have pep: you run it from ' .. short(pep.own_dir) or nil)
  if name then
    local section = sheet:section('spec', 'what pep hands vim.pack for itself')
    local spec = { src = p.src, name = p.name, version = p.version }
    sheet:fields(section, spec, spec_fields)
  end
  return sheet.rows
end

-- The waterfall -----------------------------------------------------------------------

---@class pep.ui.Bar a row of the waterfall
---@field id string
---@field icon string
---@field icon_hl string
---@field name string
---@field name_hl string
---@field spans pep.ui.Span[]
---@field from integer hrtime it is sorted by
---@field ms number
---@field ms_hl? string
---@field sheet? fun(ctx: pep.Ctx): pep.Row[] what <Enter> opens below it
---@field within? pep.ui.Bar[] of a phase: what ran in it, below it until you close that

--- When something began, from when Neovim started.
---@param ns number
---@return string
local function since(ns)
  local s = ns / 1e9
  if s < 1 then
    return ('+%dms'):format(math.floor(s * 1000))
  end
  return s < 60 and ('+%.1fs'):format(s) or ('+%dm%02ds'):format(math.floor(s / 60), math.floor(s % 60))
end

--- What set off a burst: what loaded its first plugin.
---@param burst pep.ui.Burst
---@return string
local function cause(burst)
  for _, s in ipairs(burst.spans) do
    local why = s.plugin and s.plugin.reason
    if why and not why:find('^dep of ') then
      return why == 'command' and ':Pep load' or why
    elseif s.when then
      return s.when
    end
  end
  return 'pep'
end

---@param list pep.ui.Bar[]
local function in_order(list)
  table.sort(list, function(a, b)
    if a.from ~= b.from then
      return a.from < b.from
    end
    return a.id < b.id
  end)
end

--- A burst's rows but for its heading, in the order they began: each phase with what ran in
--- it, and what ran in none.
---@param burst pep.ui.Burst
---@param id string the burst's
---@return pep.ui.Bar[]
local function bars(burst, id)
  local list, phases, rest = {}, {}, {} ---@type pep.ui.Bar[], pep.ui.Span[], pep.ui.Span[]
  local groups = {} ---@type table<pep.ui.Span, pep.ui.Bar> phase -> its row
  local loads = {} ---@type table<pep.Plugin, { from?: integer, spans: pep.ui.Span[] }>
  for _, s in ipairs(burst.spans) do
    table.insert(s.kind == 'phase' and phases or rest, s)
    if s.kind == 'phase' then
      -- By when it began: the number of spans before it grows, as a phase is told of at its end.
      local bar = {
        id = ('%s/%s %d'):format(id, s.name, s.from),
        icon = '',
        icon_hl = 'PepText',
        name = s.name,
        name_hl = 'PepText',
        spans = { s },
        from = s.from,
        ms = (s.to - s.from) / 1e6,
        ms_hl = 'PepDim',
        within = {},
      }
      groups[s], list[#list + 1] = bar, bar
    elseif s.plugin then
      local load = loads[s.plugin] or { spans = {} }
      loads[s.plugin] = load
      load.from = load.from or s.name == 'packadd' and s.from or nil
      table.insert(load.spans, s)
    end
  end

  --- The rows what began at `from` goes among: those of the shortest phase that ran then.
  ---@param from integer
  ---@return pep.ui.Bar[] rows, string id what their ids begin with
  local function home(from)
    local best ---@type pep.ui.Span?
    for _, s in ipairs(phases) do
      if s.from <= from and from <= s.to and (not best or s.to - s.from < best.to - best.from) then
        best = s
      end
    end
    if best then
      return groups[best].within, groups[best].id
    end
    return list, id
  end

  local of = {} ---@type table<string, pep.ui.Bar>
  for _, s in ipairs(rest) do
    local p, ms = s.plugin, (s.to - s.from) / 1e6
    if p then
      -- Its load stays in one piece, where a config that waits outlives the phase; its init
      -- ran on its own, long before.
      local from = s.name ~= 'init' and loads[p].from or s.from
      local rows, below = home(from)
      local key = below .. '/' .. p.name
      local bar = of[key]
      if bar then
        table.insert(bar.spans, s)
        bar.ms, bar.from = bar.ms + ms, s.name == 'packadd' and from or bar.from
      else
        local icon, _, hl = plugins.status(p)
        bar = {
          id = key,
          icon = icon,
          icon_hl = hl,
          name = p.name,
          name_hl = p.state == 'failed' and 'PepFailed' or p.state == 'loaded' and 'PepName' or 'PepNameWaiting',
          spans = { s },
          from = from,
          ms = ms,
          sheet = function(ctx)
            return plugin_sheet(p, loads[p].spans, key, ctx)
          end,
        }
        of[key], rows[#rows + 1] = bar, bar
      end
    else
      local rows, below = home(s.from)
      rows[#rows + 1] = {
        id = ('%s/%s %d'):format(below, s.kind, s.from),
        icon = 'ƒ',
        icon_hl = 'PepSpanRun',
        name = s.name,
        name_hl = s.ok and 'PepNameWaiting' or 'PepFailed',
        spans = { s },
        from = s.from,
        ms = ms,
      }
    end
  end
  in_order(list)
  for _, bar in pairs(groups) do
    in_order(bar.within)
  end

  -- pep's own work comes before its phases: those, less what ran in them of yours.
  if #phases > 0 then
    local own = timeline.without(phases, rest)
    local bar = {
      id = id .. '/pep',
      icon = '✦',
      icon_hl = 'PepLoaded',
      name = 'pep.nvim',
      name_hl = 'PepName',
      spans = own,
      ms = timeline.covered(own),
      sheet = function(ctx)
        return pep_sheet(id .. '/pep', ctx)
      end,
    }
    table.insert(list, 1, bar)
  end
  local first = burst.spans[1]
  if burst.startup and first and first.from - burst.from > 5e5 then
    table.insert(list, 1, {
      id = id .. '/before',
      icon = '·',
      icon_hl = 'PepDim',
      name = 'before pep',
      name_hl = 'PepDim',
      spans = { { kind = 'before', name = '', from = burst.from, to = first.from, ok = true } },
      ms = (first.from - burst.from) / 1e6,
      ms_hl = 'PepDim',
    })
  end
  return list
end

--- What startup came to, and what the colors are.
---@param rows pep.Row[]
---@param startup pep.ui.Burst
---@param width integer
local function summary(rows, startup, width)
  local phases, steps, runs, seen = {}, {}, {}, {}
  for _, s in ipairs(startup.spans) do
    table.insert(s.kind == 'phase' and phases or s.kind == 'run' and runs or steps, s)
    if s.plugin and s.name == 'packadd' then
      seen[s.plugin] = true
    end
  end
  local loaded = #vim.tbl_filter(function(p)
    return p.state == 'loaded'
  end, require('pep').plugins())
  local own = timeline.covered(timeline.without(phases, vim.list_extend(vim.list_slice(steps), runs)))
  local row = { { '   ' } } ---@type pep.Row
  ---@param icon string
  ---@param hl string
  ---@param what string
  ---@param ms? number
  local function add(icon, hl, what, ms)
    row[#row + 1] = { icon .. ' ', hl }
    row[#row + 1] = { what .. ' ', 'PepText' }
    row[#row + 1] = { (ms and plugins.ms(ms) or '') .. '   ', hl }
  end
  add('↯', 'PepUpdate', 'startup', require('pep').base_stats().startup_ms)
  add('✦', 'PepLoaded', 'pep', own)
  add('●', 'PepLoaded', ('%d plugins at startup'):format(vim.tbl_count(seen)), timeline.covered(steps))
  if #runs > 0 then
    add('ƒ', 'PepSpanRun', ('%d of your functions'):format(#runs), timeline.covered(runs))
  end
  add('◷', 'PepDim', ('%d loaded by now'):format(loaded))
  rows[#rows + 1] = cells.clip(row, width - 1)

  local legend = { { '   ' } } ---@type pep.Row
  for _, name in ipairs(parts) do
    vim.list_extend(legend, { { '━ ', looks[name] }, { name .. '   ', 'PepDim' } })
  end
  vim.list_extend(legend, { { '━ ', 'PepSpanPep' }, { 'pep and Neovim   ', 'PepDim' } })
  vim.list_extend(legend, { { '━ ', 'PepSpanRun' }, { 'your functions', 'PepDim' } })
  rows[#rows + 1] = cells.clip(legend, width - 1)
end

--- Its tab has no number: the bar has the keys beside the tabs.
---@return integer
function M.count()
  return 0
end

---@param ctx pep.Ctx
---@return pep.Row[]
function M.rows(ctx)
  if #ctx.spans == 0 then
    return { { { '   Nothing was recorded: the ui add-on came on after everything had loaded.', 'PepDim' } } }
  end
  local pep = require('pep')
  local start = pep.start_time()
  local bursts = timeline.bursts(ctx.spans, start, start + math.floor(pep.base_stats().startup_ms * 1e6))
  local rows = {} ---@type pep.Row[]
  summary(rows, bursts[1], ctx.width)

  -- The names, then how long, then the bars: these get what is left.
  local label = math.min(math.max(math.floor(ctx.width * 0.3), 22), 38)
  local room = math.max(ctx.width - label - 12, 8)

  for _, burst in ipairs(bursts) do
    if #burst.spans > 0 then
      rows[#rows + 1] = { { '' } }
      local id = burst.startup and 'profile startup' or ('profile %d'):format(burst.from)
      local open = ctx.open[id] ~= false
      local title = burst.startup and 'Startup' or ('%s %s'):format(since(burst.from - start), cause(burst))
      local axis = timeline.axis(burst, room)
      local ms = burst.startup and pep.base_stats().startup_ms or timeline.covered(burst.spans)
      rows[#rows + 1] = {
        id = id,
        fold = id,
        open = open,
        { open and ' ▾ ' or ' ▸ ', 'PepSection' },
        { cells.fit(title, label - 3), 'PepSection' },
        { cells.fit(plugins.ms(ms), 9, true) .. '  ', 'PepText' },
        unpack(timeline.labels(axis)),
      }

      ---@param list pep.ui.Bar[]
      ---@param indent integer
      local function add(list, indent)
        for _, bar in ipairs(list) do
          local group = bar.within and #bar.within > 0
          local folds = group or bar.sheet ~= nil
          -- A phase is open until you close it, as its burst is; a plugin, once you open it.
          local shown = folds and (ctx.open[bar.id] == true or group and ctx.open[bar.id] == nil)
          local hl = group and 'PepSection' or 'PepDim'
          local row = { ---@type pep.Row
            id = bar.id,
            fold = folds and bar.id or nil,
            open = shown,
            { (' '):rep(indent) .. (folds and (shown and ' ▾ ' or ' ▸ ') or '   '), hl },
            { bar.icon ~= '' and bar.icon .. ' ' or '', bar.icon_hl },
          }
          if group then
            row[#row + 1] = { bar.name .. ' ', 'PepSection' }
            row[#row + 1] = { cells.fit(tostring(#bar.within), label - cells.width(row)), 'PepDim' }
          else
            row[#row + 1] = { cells.fit(bar.name, label - cells.width(row)), bar.name_hl }
          end
          row[#row + 1] = { cells.fit(plugins.ms(bar.ms), 9, true) .. '  ', bar.ms_hl or plugins.speed(bar.ms) }
          vim.list_extend(row, timeline.bar(axis, bar.spans, color))
          rows[#rows + 1] = row
          if shown and group then
            add(bar.within, indent + 2)
          elseif shown then
            vim.list_extend(rows, bar.sheet(ctx))
          end
        end
      end
      add(open and bars(burst, id) or {}, 0)
    end
  end
  return rows
end

--- Nothing on it moves by itself: each part shows once it has run.
---@return boolean
function M.moving()
  return false
end

return M
