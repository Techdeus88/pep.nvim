-- The Profile view: what ran at startup and when, then each time something loaded after it;
-- and of each plugin, the options it was given beside its defaults, what vim.pack says of it
-- and its spec; of pep the same.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local timeline = require('pep.addons.ui.timeline')
local values = require('pep.addons.ui.values')

-- A plugin that keeps its defaults in a local of its config module, and writes into the
-- options it gets.
local dir = vim.fs.joinpath(H.home, 'tuned')
H.write(dir .. '/lua/tuned/init.lua', { "return { setup = function(o) require('tuned.config').setup(o) end }" })
H.write(dir .. '/lua/tuned/config.lua', {
  'local M = {}',
  'local defaults = { speed = 1, look = { color = "red", size = 2 }, list = { 1, 2 } }',
  'function M.setup(o)',
  '  M.options = vim.tbl_deep_extend("force", {}, defaults, o)',
  '  o.look = nil',
  'end',
  'return M',
})

pep.now(function()
  vim.uv.sleep(5)
end)
pep.setup({
  confirm = false,
  build_timeout = 120,
  addons = { ui = true },
  specs = {
    {
      { dir = dir, name = 'tuned', load = 'now', opts = { speed = 3, look = { color = 'red' }, extra = true } },
      {
        H.src('alpha.nvim'),
        load = 'now',
        init = function()
          vim.uv.sleep(3)
        end,
        opts = { a = 1 },
        config = function()
          vim.uv.sleep(8)
        end,
      },
      { H.src('beta.nvim'), event = 'User BetaGo' },
      { H.src('broken.nvim'), event = 'User BrokenGo', opts = {} },
      { H.src('gamma'), cmd = 'GammaGo' },
    },
  },
})

---@return string[]
local function lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end
--- The first line with `text`, without what comes before that.
---@param text string plain
---@return string? line, integer? number
local function find(text)
  for i, line in ipairs(lines()) do
    local at = line:find(text, 1, true)
    if at then
      return line:sub(at), i
    end
  end
end
---@param text string
local function go(text)
  vim.api.nvim_win_set_cursor(0, { assert(select(2, find(text)), text), 0 })
  vim.api.nvim_exec_autocmds('CursorMoved', { buffer = 0 })
end
---@param text string
local function shows(text)
  H.wait(function()
    return find(text) ~= nil
  end, '`' .. text .. '` in ' .. table.concat(lines(), '\n'))
end
--- Where the bar of a row begins and ends, in cells.
---@param text string
---@return integer from, integer to
local function bar(text)
  local line = lines()[assert(select(2, find(text)), text)]
  local from, to
  for i = 0, vim.fn.strchars(line) - 1 do
    if vim.list_contains({ '━', '╸', '╺' }, vim.fn.strcharpart(line, i, 1)) then
      from, to = from or i, i
    end
  end
  return from, to
end

---@param from number ms
---@param to number ms
---@param more? table
---@return pep.ui.Span
local function span(from, to, more)
  local s = { kind = 'step', name = 'config', from = from * 1e6, to = to * 1e6, ok = true }
  return vim.tbl_extend('force', s, more or {})
end

H.after_startup(function()
  -- Bursts: startup, with what began in it; after that a new one wherever nothing ran for long.
  local bursts = timeline.bursts(
    { span(5000, 5010), span(10, 30), span(5, 40, { kind = 'phase' }), span(110, 120), span(130, 140) },
    0,
    100e6
  )
  H.eq(#bursts, 3, 'startup, right after it, and much later')
  H.eq(
    { #bursts[1].spans, bursts[1].spans[1].kind, bursts[1].to },
    { 2, 'phase', 100e6 },
    'a phase before what ran in it'
  )
  H.eq({ bursts[2].from, bursts[2].to }, { 110e6, 140e6 }, 'a short break is no new burst')
  H.eq(timeline.covered({ span(0, 10), span(5, 8), span(20, 25) }), 15, 'time counts once')
  local left = timeline.without({ span(0, 10) }, { span(2, 3), span(8, 20) })
  H.eq({ #left, timeline.covered(left) }, { 2, 7 }, 'a phase less what ran in it')

  -- The axis and the bars on it.
  local axis = timeline.axis({ from = 0, to = 100e6, startup = true, spans = {} }, 60)
  H.eq(timeline.labels(axis)[1][1], '0           20ms        40ms        60ms        80ms', 'round steps')
  local text = ''
  for _, part in
    ipairs(timeline.bar(axis, { span(50, 100) }, function()
      return 'X'
    end))
  do
    text = text .. part[1]
  end
  H.eq(vim.fn.strchars(text), 60, 'as wide as its axis')
  H.eq(
    { text:find('━', 1, true) == #vim.fn.strcharpart(text, 0, 30) + 1, vim.fn.strcharpart(text, 30) },
    { true, ('━'):rep(30) },
    'the second half'
  )
  for _, width in ipairs({ 8, 30, 200 }) do
    for _, ms in ipairs({ 0, 0.001, 0.4, 7, 999, 1000, 93000 }) do
      local a = timeline.axis({ from = 0, to = ms * 1e6, startup = true, spans = {} }, width)
      H.eq(#timeline.labels(a)[1][1] <= width and #a.ticks > 0, true, ('%gms on %d cells'):format(ms, width))
    end
  end

  -- Values and options.
  H.eq(values.one({ 'a', b = { c = 1.5, ['d e'] = false } }), '{ "a", b = { c = 1.5, ["d e"] = false } }', 'a table')
  local loop = { 1 }
  loop.self = loop
  H.eq(values.one(loop), '{ 1, self = { … } }', 'one that holds itself')
  H.eq(values.one(H.ready):match('^function · helpers.lua:%d+$') ~= nil, true, 'a function: where it is')
  H.eq(values.lines('k', { aaaa = 'bbbbbbbb', c = { 1, 2 } }, 20), {
    'k = {',
    '  aaaa = "bbbbbbbb"',
    '  c = { 1, 2 }',
    '}',
  }, 'over more lines where it does not fit')
  local how = {}
  for _, o in ipairs(values.compare({ a = 1, b = { c = false, d = 2 }, x = 1 }, { a = 1, b = { c = true, e = 5 } })) do
    how[o.path] = o.how
  end
  H.eq(how, { a = 'same', ['b.c'] = 'changed', ['b.d'] = 'new', ['b.e'] = 'kept', x = 'new' }, 'option by option')

  vim.o.columns, vim.o.lines = 130, 70
  pep.open()
  H.press('<Tab><Tab>==')
  shows('▾ Startup')
  H.wait(function()
    return vim.api.nvim_win_get_height(0) > 60
  end, 'it to grow')

  -- The waterfall: in the order it ran, each phase with what ran in it.
  local shown = {}
  for _, line in ipairs(lines()) do
    shown[#shown + 1] = line:match('^(.-)%s+[%d.]+m?s  ')
  end
  H.eq(vim.list_slice(shown, #shown - 10), {
    ' ▾ Startup',
    '   · before pep',
    ' ▸ ✦ pep.nvim',
    '   specs',
    '   install',
    ' ▾ init 1',
    '   ▸ ● alpha.nvim',
    ' ▾ now 3',
    '   ▸ ● tuned',
    '   ▸ ● alpha.nvim',
    '     ƒ ui_profile.lua:23',
  }, 'from first to last\n' .. table.concat(lines(), '\n'))
  local _, before = bar('before pep')
  local from, to = bar('● alpha.nvim')
  local now_from, now_to = bar('▾ now')
  local fn_from, fn_to = bar('ƒ ui_profile')
  H.eq(before < from and from <= to and to <= now_from, true, 'the bars step down')
  H.eq(now_from <= fn_from and fn_to <= now_to, true, 'what ran in a phase is below its bar')
  H.eq(find('● 2 plugins at startup') ~= nil and find('ƒ 1 of your functions ') ~= nil, true, 'what it came to')
  H.eq(find('gamma'), nil, 'only what ran')

  -- A phase closes, and opens again; one with nothing in it does neither.
  go('▾ now')
  H.press('<CR>')
  H.eq({ find('● tuned'), (find('▸ now 3')) ~= nil }, { nil, true }, 'closed')
  H.eq(find('● alpha.nvim') ~= nil, true, 'only that one')
  H.press('<CR>')
  H.eq(find('● tuned') ~= nil, true, 'open again')
  local all = #lines()
  go('   install')
  H.press('<CR>')
  H.eq(#lines(), all, 'nothing to close')
  -- An init hook's row has the details too, and the load's parts with it.
  go('● alpha.nvim')
  H.press('<CR>')
  H.eq(find('━ init 3') ~= nil and find('loaded #2 by now') ~= nil, true, 'all parts of its load')
  H.press('<CR>')
  H.eq(#lines(), all, 'one row opens, not both')

  local function ms(text_before)
    return tonumber(find(text_before):match('([%d.]+)ms'))
  end
  local phases = 0
  for _, name in ipairs({ '   specs  ', '   install  ', '▾ init', '▾ now' }) do
    phases = phases + ms(name)
  end
  H.eq(phases - ms('✦ pep.nvim') >= 15, true, 'what ran in a phase is not pep’s own time')

  -- What loads later gets an axis of its own.
  vim.wait(600)
  vim.cmd('doautocmd User BetaGo')
  shows('event User BetaGo')
  H.eq(find('● beta.nvim') ~= nil, true, 'with its plugins')
  vim.wait(600)
  vim.cmd('doautocmd User BrokenGo')
  shows('✗ broken.nvim')

  -- A plugin: its options beside its defaults, as they were before it wrote into them.
  go('● tuned')
  H.press('<CR>')
  H.eq(
    find('opts  given'),
    'opts  given to tuned.setup() · 1 changed · 1 not in its defaults · 1 same as the default',
    'what is whose'
  )
  H.eq(find('~ speed'), '~ speed      3  default 1', 'one you changed')
  H.eq(find('+ extra'), '+ extra      true', 'one it does not know')
  H.eq(find('= look.color'), '= look.color "red"', 'one as it was')
  H.eq(find('defaults  '), 'defaults  2 more, as they are · tuned.config', 'the rest, closed')
  go('▸ defaults')
  H.press('<CR>')
  H.eq({ (find('list ')), (find('look.size')) }, { 'list      { 1, 2 }', 'look.size 2' }, 'open')
  H.eq(find('vim.pack  '), 'vim.pack  a local folder: vim.pack does not have it', 'none of vim.pack')
  H.eq(find('spec  '):match('%(spec 1%)$'), '(spec 1)', 'where its spec is')
  H.eq(find('opts = {'), 'opts = { extra = true, look = { color = "red" }, speed = 3 }', 'its spec, as you wrote it')
  -- The cursor goes through all of it, and <Enter> closes the part it is in.
  go('~ speed')
  H.press('<CR>')
  H.eq({ find('~ speed'), vim.api.nvim_get_current_line():find('▸ opts') ~= nil }, { nil, true }, 'a part closes')
  go('● tuned')
  H.press('<CR>')
  H.eq(find('opts  given'), nil, 'and all of it')

  -- What vim.pack.get() returns, without git until you ask for that.
  go('● alpha.nvim')
  H.press('<CR>')
  shows('active = true')
  H.eq(find('opts  given'), 'opts  given to its config function · 1 given · its defaults are not known', 'says so')
  H.eq(find('rev = '), ('rev = "%s"'):format(H.plugin('alpha.nvim').rev), 'its commit')
  H.eq(find('branches = '), nil, 'no git yet')
  H.eq(find('config = function · ui_profile.lua:') ~= nil, true, 'a function of its spec')
  pep.get('alpha.nvim')
  shows('branches = { "main" }')
  go('● alpha.nvim')
  H.press('<CR>')

  -- One that failed.
  go('✗ broken.nvim')
  H.press('<CR>')
  shows('boom')
  H.press('<CR>')

  -- pep itself.
  go('✦ pep.nvim')
  H.press('<CR>')
  H.eq(find('~ build_timeout'):match('%d+%s+default %d+'), '120  default 300', 'its options beside its defaults')
  H.eq(find('it does not have pep: you run it from') ~= nil, true, 'a checkout of yours')
  -- As setup() registers pep when vim.pack has it.
  local own, state = require('pep.own'), require('pep.state')
  own.name = 'pep.nvim'
  state.plugins['pep.nvim'] = { name = 'pep.nvim', src = 'https://example.com/pep', data = {}, state = 'loaded' }
  H.press('<CR><CR>')
  shows('src = "https://example.com/pep"')
  state.plugins['pep.nvim'], own.name = nil, nil

  -- Nothing to show, where the add-on came on too late to see it.
  pep.addon('ui', false)
  pep.addon('ui', true)
  pep.open()
  H.press('<Tab><Tab>')
  shows('Nothing was recorded')
  pep.close()
end)
