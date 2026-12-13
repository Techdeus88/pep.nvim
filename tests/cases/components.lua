-- The components add-on, for a statusline: pep.components.status(), what pep is doing now;
-- .progress(), how far that is; .updates(), how many plugins have one. Nothing when idle; a
-- spinner until there is a percent; a name for one plugin, a count for several. The bars are
-- redrawn while there is work, and no longer. Each can be left out, or given options.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')
local state = require('pep.state')

local gate = vim.fs.joinpath(H.home, 'gate')
local function build()
  return ('while [ ! -e %s ]; do sleep 0.05; done'):format(gate)
end

local src, dir = H.own('beta.nvim')
pep.setup({
  confirm = false,
  addons = { components = true, updates = true },
  specs = {
    {
      { H.src('gamma'), cmd = 'GammaGo', build = build() },
      { H.src('alpha.nvim'), cmd = 'AlphaCmd' },
      { src, cmd = 'BetaGo' },
    },
  },
})

--- Let the add-on read the events there are.
local function settle()
  for _ = 1, 2 do
    local ticked = false
    vim.schedule(function()
      ticked = true
    end)
    H.wait(function()
      return ticked
    end, 'a tick')
  end
end

--- A component's text as a statusline draws it.
---@param name 'status'|'progress'|'updates'
---@param opts? string the options, in Vimscript
---@return table
local function drawn(name, opts)
  local expr = ("%%{%%v:lua.require'pep'.components.%s(%s)%%}|"):format(name, opts or '')
  return vim.api.nvim_eval_statusline(expr, { highlights = true, maxwidth = 200 })
end

H.after_startup(function()
  local alpha, beta, gamma = H.plugin('alpha.nvim'), H.plugin('beta.nvim'), H.plugin('gamma')

  -- A build that began while Neovim started.
  H.wait(function()
    return gamma.activity == 'building'
  end, 'the build to start')
  H.eq(
    pep.progress(),
    { kind = 'building', done = 0, total = 1, names = { 'gamma' } },
    'work that began during startup'
  )
  H.eq(drawn('status').str:match('^%S+ (.*)$'), 'building gamma|', 'no percent: a spinner, then the name')
  H.eq(drawn('progress').str, '|', 'and no meter')
  local redraws, redrawstatus = 0, vim.cmd.redrawstatus
  rawset(vim.cmd, 'redrawstatus', function(o)
    redraws = redraws + 1
    return redrawstatus(o)
  end)
  H.wait(function()
    return redraws >= 2
  end, 'redraws while it builds', 2000)

  vim.fn.writefile({}, gate)
  H.wait(function()
    return gamma.activity == nil
  end, 'the build to end')
  settle()
  local c = assert(pep.components)
  H.eq({ c.status(), c.progress(), c.updates(), pep.progress() }, { '', '', '' }, 'idle: nothing')
  H.eq(drawn('status', "{'hl': 'DiagnosticInfo'}").str, '|', 'and nothing drawn')
  vim.wait(250)
  local last = redraws
  vim.wait(300)
  H.eq(redraws, last, 'no redraw when idle')

  -- Several at once: a count, and the average of how far they are.
  local list = { alpha, beta, gamma }
  for _, p in ipairs(list) do
    state.activity(p, 'installing')
  end
  settle()
  H.eq(pep.progress().percent, nil, 'nothing has said how far it is')
  alpha.percent = 50
  H.eq(drawn('status').str, 'installing 0/3|', 'what it does; no spinner once there is a percent')
  H.eq(drawn('progress').str, '█▌          16%|', 'the meter, by eighths of a cell')
  H.eq(drawn('progress', "{'width': 0}").str, ' 16%|', 'width 0: no meter')
  local before = 0
  for _, p in ipairs(list) do
    for _, percent in ipairs({ 20, 60, 100 }) do
      p.percent = math.max(p.percent or 0, percent)
      local now = pep.progress().percent
      H.eq(now >= before, true, 'never goes back')
      before = now
    end
    if p ~= gamma then
      state.activity(p, nil)
      H.eq(pep.progress().percent >= before, true, 'nor when one ends')
      settle()
      H.eq(pep.progress().percent >= before, true, 'nor a tick later')
    end
  end
  H.eq(
    pep.progress(),
    { kind = 'installing', done = 3, total = 3, percent = 100, names = { 'gamma' } },
    'one at 100% counts as done, though it has yet to end'
  )

  -- The highlight covers the component only.
  local d = drawn('progress', "{'hl': 'DiagnosticInfo'}")
  H.eq(d.str, '██████████ 100%|', 'the same text')
  local groups = vim.tbl_map(function(h)
    return { h.start, h.group }
  end, d.highlights)
  local last_group = groups[#groups]
  H.eq(
    vim.list_contains(
      vim.tbl_map(function(g)
        return g[2]
      end, groups),
      'DiagnosticInfo'
    ),
    true,
    'hl is on it'
  )
  H.eq({ last_group[1], last_group[2] ~= 'DiagnosticInfo' }, { #d.str - 1, true }, "then the bar's own is back")

  -- Kinds in order: what you wait for comes first.
  state.activity(alpha, 'checking')
  settle()
  H.eq(pep.progress().kind, 'installing', 'installing before checking')
  state.activity(gamma, nil)
  settle()
  H.eq(pep.progress().kind, 'checking', 'then what is left')
  state.activity(alpha, nil)
  settle()
  H.eq(pep.progress(), nil, 'and nothing')

  -- Options in setup() or pep.addon(), and what is left out.
  pep.addon('components', { status = false, updates = { icon = 'new' }, clock = true })
  H.eq(H.noted('there is no `clock`; there are status, progress, updates'), true, 'a name there is not')
  c = assert(pep.components)
  H.eq({ c.status, type(c.progress), type(c.updates) }, { nil, 'function', 'function' }, 'left out')
  H.commit(dir, 'one')

  -- A check knows its total from the start, though it fetches a few at a time.
  local totals = {}
  local off = events.on('Progress', function()
    local p = pep.progress()
    totals[#totals + 1] = p and p.total
  end)
  local checked
  events.on('Checked', function()
    checked = true
  end)
  vim.cmd('Pep check')
  H.wait(function()
    return checked
  end, 'the check', 15000)
  off()
  settle()
  H.eq({ totals[1], totals[2] }, { 3, 3 }, 'the total of a check does not grow')
  H.eq(pep.progress(), nil, 'done checking')
  H.eq(drawn('updates').str, 'new 1|', 'one has an update')
  H.eq(drawn('updates', "{'icon': '+'}").str, '+ 1|', 'what you pass wins')
  pep.addon('updates', false)
  H.eq(drawn('updates').str, '|', 'nothing without the updates add-on')
  pep.addon('components')

  -- An update that finds nothing new never gets a plugin, and still ends.
  vim.cmd('Pep! update beta.nvim')
  local moved
  events.on('Updated', function()
    moved = true
  end)
  H.wait(function()
    return moved
  end, 'the update of one', 15000)
  settle()
  local seen, updated = {}, nil
  events.on('PackOp', function(op)
    seen = op.op == 'update' and pep.progress() or seen
  end)
  events.on('Updated', function()
    updated = true
  end)
  vim.cmd('Pep! update')
  H.wait(function()
    return updated
  end, 'the update', 15000)
  H.eq(seen, { kind = 'updating', done = 0, total = 0, names = {} }, 'updating, with nothing new yet')
  settle()
  H.eq(pep.components.status(), '', 'done updating')

  -- A name with a % in it is text, not a statusline item.
  local odd = vim.tbl_extend('force', {}, alpha, { name = 'odd%f' })
  state.plugins['odd%f'] = odd
  state.activity(odd, 'building')
  settle()
  H.eq(drawn('status').str:match('^%S+ (.*)$'), 'building odd%f|', '% is escaped')
  state.activity(odd, nil)
  state.plugins['odd%f'] = nil
end)
