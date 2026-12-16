-- The Plugins view puts what asks to be seen first, each kind under a line that names it:
-- what pep works on now and what has an update. The rest follow under Load order; with none
-- of those there are no such lines. While a batch of installs runs, its plugins are under
-- Working or Installed, and say nothing of how they load until the batch is done.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, state, events = require('pep'), require('pep.state'), require('pep.events')

local src, dir = H.own('gamma')
pep.setup({
  confirm = false,
  addons = { ui = true, updates = true },
  specs = {
    {
      { H.src('alpha.nvim'), load = 'now' },
      { H.src('beta.nvim'), load = 'later' },
      { src, name = 'gamma', cmd = 'GammaGo' },
      { H.src('oncy'), event = 'User OncyGo' },
    },
  },
})

--- Each line as the group it is under and what is on it: a heading, or a plugin's name.
---@return string[]
local function layout()
  local out = {}
  for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    local head = line:match('^%s*(%u[%l ]+) %d+')
    local name = H.row_name(line)
    if head and not line:find('‹') then
      out[#out + 1] = '# ' .. head
    elseif name then
      out[#out + 1] = name
    end
  end
  return out
end
---@param want string[]
---@param what string
local function becomes(want, what)
  local ok = vim.wait(10000, function()
    return vim.deep_equal(layout(), want)
  end, 20)
  H.eq(ok and want or layout(), want, what)
end
---@param name string
---@return string
local function line_of(name)
  for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if H.row_name(line) == name then
      return line
    end
  end
  return ''
end
local plain = { 'alpha.nvim', 'beta.nvim', 'gamma', 'oncy' }

H.after_startup(function()
  pep.open()
  becomes(plain, 'the installs at startup are over: nothing to show first, and no headings')

  -- pep works on one.
  state.activity(H.plugin('oncy'), 'getting')
  becomes({ '# Working', 'oncy', '# Load order', 'alpha.nvim', 'beta.nvim', 'gamma' }, 'what pep works on comes first')
  state.activity(H.plugin('oncy'), nil)
  becomes(plain, 'and goes back once it is done')

  -- A batch of installs: what is in says only that, loaded or not, until all of it is. The
  -- newest in comes first under Installed, and the cursor goes with it.
  local names = { 'alpha.nvim', 'gamma', 'oncy' }
  local function at()
    return H.row_name(vim.api.nvim_get_current_line())
  end
  events.emit('Installing', { names = names })
  state.activity(H.plugin('gamma'), 'installing')
  state.activity(H.plugin('oncy'), 'installing')
  becomes(
    { '# Working', 'gamma', 'oncy', '# Installed', 'alpha.nvim', '# Load order', 'beta.nvim' },
    'what installs, then what is in'
  )
  local alpha = line_of('alpha.nvim')
  H.eq(alpha:find('· installed alpha.nvim', 1, true) ~= nil, true, 'in, and nothing more: ' .. alpha)
  H.eq(alpha:find('→', 1, true), nil, 'not how long it took to load: ' .. alpha)
  H.eq(at(), 'alpha.nvim', 'the cursor is on what is in')
  state.activity(H.plugin('oncy'), nil)
  becomes({ '# Working', 'gamma', '# Installed', 'oncy', 'alpha.nvim', '# Load order', 'beta.nvim' }, 'oncy in')
  H.eq(at(), 'oncy', 'the cursor goes to the newest in')
  state.activity(H.plugin('gamma'), nil)
  becomes({ '# Installed', 'gamma', 'oncy', 'alpha.nvim', '# Load order', 'beta.nvim' }, 'gamma in, first')
  H.eq(at(), 'gamma', 'and on to the next')

  -- Moved by you, it stays where you put it.
  H.press('G')
  H.eq(at(), 'beta.nvim', 'you moved it')
  state.activity(H.plugin('alpha.nvim'), 'installing')
  becomes({ '# Working', 'alpha.nvim', '# Installed', 'gamma', 'oncy', '# Load order', 'beta.nvim' }, 'again')
  state.activity(H.plugin('alpha.nvim'), nil)
  becomes({ '# Installed', 'alpha.nvim', 'gamma', 'oncy', '# Load order', 'beta.nvim' }, 'alpha in, first')
  H.eq(at(), 'beta.nvim', 'the cursor stays where you put it')

  events.emit('Installed', { names = names, failed = {}, ms = 1 })
  becomes(plain, 'the batch is done: each row as it always is')
  H.eq(
    line_of('alpha.nvim'):find('● alpha.nvim .* → ') ~= nil,
    true,
    'loaded, and how long: ' .. line_of('alpha.nvim')
  )
  H.eq(at(), 'beta.nvim', 'with the cursor on the same plugin')

  -- The next batch is followed again, and once it is over the cursor is back at the top.
  events.emit('Installing', { names = { 'oncy' } })
  becomes({ '# Installed', 'oncy', '# Load order', 'alpha.nvim', 'beta.nvim', 'gamma' }, 'a batch of one')
  H.eq(at(), 'oncy', 'a new batch: the cursor follows it')
  events.emit('Installed', { names = { 'oncy' }, failed = {}, ms = 1 })
  becomes(plain, 'over')
  H.eq({ at(), vim.fn.line('w0') }, { 'alpha.nvim', 1 }, 'back on the first, from the top')

  -- A check finds an update.
  H.commit(dir, 'one')
  H.commit(dir, 'two')
  local task = pep.check({ 'gamma' })
  H.wait(function()
    return task:completed()
  end, 'the check')
  becomes({ '# Updates', 'gamma', '# Load order', 'alpha.nvim', 'beta.nvim', 'oncy' }, 'what has an update')
  H.eq(vim.api.nvim_buf_get_lines(0, 0, -1, false)[3]:find('u updates one, U all', 1, true) ~= nil, true, 'with how')

  -- Numbers run on across the groups.
  H.press('#')
  local numbered = {}
  for _, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    local n, name = l:match('^%s*(%d+) .- ([%w.]+) %x%x%x%x%x%x%x')
    if n then
      numbered[#numbered + 1] = n .. ' ' .. name
    end
  end
  H.eq(numbered, { '1 gamma', '2 alpha.nvim', '3 beta.nvim', '4 oncy' }, 'numbered on, past the headings')
  H.press('#')

  -- Updated, it is where it always is.
  vim.cmd('Pep! update gamma')
  becomes(plain, 'updated: no group of its own')
end)
