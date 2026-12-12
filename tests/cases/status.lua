-- The status add-on: pep.status() and pep.progress(), what pep is doing now, for a statusline. Nothing when
-- idle; a spinner until there is a percent; a name for one plugin, a count for several.
-- The bars are redrawn while there is work, and no longer.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')
local state = require('pep.state')

local gate = vim.fs.joinpath(H.home, 'gate')
local function build()
  return ('while [ ! -e %s ]; do sleep 0.05; done'):format(gate)
end

pep.setup({
  confirm = false,
  addons = { status = true, updates = true },
  specs = {
    {
      { H.src('gamma'), cmd = 'GammaGo', build = build() },
      { H.src('alpha.nvim'), cmd = 'AlphaCmd' },
      { H.src('beta.nvim'), cmd = 'BetaGo' },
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

--- The text as a statusline draws it.
---@param opts? string the options, in Vimscript
---@return table
local function drawn(opts)
  local expr = ("%%{%%v:lua.require'pep'.status(%s)%%}|"):format(opts or '')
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
  H.eq(drawn().str:match('^%S+ (.*)$'), 'building gamma|', 'no percent: a spinner, then the name')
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
  H.eq({ pep.status(), pep.progress() }, { '' }, 'idle: nothing')
  H.eq(drawn().str, '|', 'and nothing drawn')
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
  H.eq(drawn().str, 'installing 0/3 █▌          16%|', 'the meter, by eighths of a cell')
  H.eq(drawn("{'width': 0}").str, 'installing 0/3  16%|', 'width 0: no meter')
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

  -- The highlight covers the meter only.
  local d = drawn("{'hl': 'DiagnosticInfo'}")
  H.eq(d.str, 'installing 3/3 ██████████ 100%|', 'the same text')
  local groups = vim.tbl_map(function(h)
    return { h.start, h.group }
  end, d.highlights)
  H.eq(groups[2], { 15, 'DiagnosticInfo' }, 'hl starts at the meter')
  H.eq(groups[3][2], groups[1][2], "then the bar's own is back")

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

  -- An update that finds nothing new never gets a plugin, and still ends.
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
  H.eq(pep.status(), '', 'done updating')

  -- A name with a % in it is text, not a statusline item.
  local odd = vim.tbl_extend('force', {}, alpha, { name = 'odd%f' })
  state.plugins['odd%f'] = odd
  state.activity(odd, 'building')
  settle()
  H.eq(drawn().str:match('^%S+ (.*)$'), 'building odd%f|', '% is escaped')
  state.activity(odd, nil)
  state.plugins['odd%f'] = nil
end)
