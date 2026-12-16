-- The Plugins view puts what asks to be seen first, each kind under a line that names it:
-- what pep works on now, what it just finished with, and what has an update. The rest
-- follow under Load order; with none of those there are no such lines.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, state = require('pep'), require('pep.state')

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

H.after_startup(function()
  pep.open()
  becomes(
    { '# Just done', 'alpha.nvim', 'beta.nvim', 'gamma', 'oncy' },
    'a first start: what it installed is what it just did'
  )
  H.eq(line_of('oncy'):find('installed oncy', 1, true) ~= nil, true, 'the row says so: ' .. line_of('oncy'))
  pep.close()
  H.wait(function()
    return vim.fn.bufexists('pep://drawer') == 0
  end, 'the drawer to close')
  pep.open()
  becomes({ 'alpha.nvim', 'beta.nvim', 'gamma', 'oncy' }, 'opened again: nothing to show first, and no headings')

  -- pep works on one.
  state.activity(H.plugin('oncy'), 'getting')
  becomes({ '# Working', 'oncy', '# Load order', 'alpha.nvim', 'beta.nvim', 'gamma' }, 'what pep works on comes first')
  state.activity(H.plugin('oncy'), nil)
  becomes({ 'alpha.nvim', 'beta.nvim', 'gamma', 'oncy' }, 'and goes back once it is done')

  -- A check finds an update.
  H.commit(dir, 'one')
  H.commit(dir, 'two')
  local task = pep.check({ 'gamma' })
  H.wait(function()
    return task:completed()
  end, 'the check')
  becomes({ '# Updates', 'gamma', '# Load order', 'alpha.nvim', 'beta.nvim', 'oncy' }, 'what has an update')
  H.eq(vim.api.nvim_buf_get_lines(0, 0, -1, false)[3]:find('u updates one, U all', 1, true) ~= nil, true, 'with how')

  -- Updated, it says so, and how far it moved.
  vim.cmd('Pep! update gamma')
  becomes({ '# Just done', 'gamma', '# Load order', 'alpha.nvim', 'beta.nvim', 'oncy' }, 'what was just updated')
  -- Once the update has also settled what the check found: no ↑ left.
  H.wait(function()
    return line_of('gamma'):find('updated gamma %x%x%x%x%x%x%x from %x%x%x%x%x%x%x · 2 commits') ~= nil
  end, 'the row to say it was updated, from where and how far: ' .. line_of('gamma'))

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

  -- It stays while the drawer is open, and goes once it opens again.
  vim.wait(200)
  H.eq(layout()[1], '# Just done', 'still there')
  pep.close()
  H.wait(function()
    return vim.fn.bufexists('pep://drawer') == 0
  end, 'the drawer to close')
  pep.open()
  becomes({ 'alpha.nvim', 'beta.nvim', 'gamma', 'oncy' }, 'gone once it has shown and the drawer opens again')

  -- What ends while the drawer is closed waits for it.
  pep.close()
  H.wait(function()
    return vim.fn.bufexists('pep://drawer') == 0
  end, 'the drawer to close')
  H.commit(dir, 'three')
  vim.fn.system({ 'git', '-C', H.plugin('gamma').path, 'fetch', '-q' })
  vim.cmd('Pep! update gamma')
  H.wait(function()
    return require('pep.addons.ui.recent').get('gamma') ~= nil
  end, 'the update')
  pep.open()
  becomes({ '# Just done', 'gamma', '# Load order', 'alpha.nvim', 'beta.nvim', 'oncy' }, 'shown when it opens')
end)
