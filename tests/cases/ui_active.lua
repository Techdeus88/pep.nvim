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

  -- A batch of installs: what is in says only that, loaded or not, until all of it is.
  local names = { 'alpha.nvim', 'gamma' }
  events.emit('Installing', { names = names })
  state.activity(H.plugin('gamma'), 'installing')
  becomes(
    { '# Working', 'gamma', '# Installed', 'alpha.nvim', '# Load order', 'beta.nvim', 'oncy' },
    'what installs, then what is in'
  )
  local alpha = line_of('alpha.nvim')
  H.eq(alpha:find('· installed alpha.nvim', 1, true) ~= nil, true, 'in, and nothing more: ' .. alpha)
  H.eq(alpha:find('→', 1, true), nil, 'not how long it took to load: ' .. alpha)
  state.activity(H.plugin('gamma'), nil)
  becomes({ '# Installed', 'alpha.nvim', 'gamma', '# Load order', 'beta.nvim', 'oncy' }, 'both in')
  events.emit('Installed', { names = names, failed = {}, ms = 1 })
  becomes(plain, 'the batch is done: each row as it always is')
  H.eq(
    line_of('alpha.nvim'):find('● alpha.nvim .* → ') ~= nil,
    true,
    'loaded, and how long: ' .. line_of('alpha.nvim')
  )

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
