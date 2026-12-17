-- The Plugins view puts what asks to be seen first, each kind under a line that names it:
-- what pep works on now and what has an update. The rest follow under Load order; with none
-- of those there are no such lines. While a batch of installs runs, no row moves: each says
-- only how far it is, and nothing of how it loads until the batch is done.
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

  -- A batch of installs: no row moves, and each says only how far it is, loaded or not, until
  -- all of it is in. The cursor is on the first not in yet.
  local names = { 'alpha.nvim', 'gamma', 'oncy' }
  local function at()
    return H.row_name(vim.api.nvim_get_current_line())
  end
  events.emit('Installing', { names = names })
  for _, name in ipairs(names) do
    state.activity(H.plugin(name), 'installing')
  end
  becomes(plain, 'a batch: each row where it is, and no headings')
  H.wait(function()
    return line_of('alpha.nvim'):find('installing alpha.nvim', 1, true) ~= nil
  end, 'alpha to say it installs: ' .. line_of('alpha.nvim'))
  H.eq(at(), 'alpha.nvim', 'the cursor on the first not in yet')
  state.activity(H.plugin('oncy'), nil)
  H.wait(function()
    return line_of('oncy'):find('· installed oncy', 1, true) ~= nil
  end, 'oncy in, where it is: ' .. line_of('oncy'))
  becomes(plain, 'no row moved')
  H.eq(at(), 'alpha.nvim', 'still on the first not in')
  state.activity(H.plugin('alpha.nvim'), nil)
  H.wait(function()
    return at() == 'gamma'
  end, 'the cursor on to the next not in: ' .. tostring(at()))
  local alpha = line_of('alpha.nvim')
  H.eq(alpha:find('· installed alpha.nvim', 1, true) ~= nil, true, 'in, and nothing more, loaded as it is: ' .. alpha)
  H.eq(alpha:find('→', 1, true), nil, 'not how long it took to load: ' .. alpha)
  becomes(plain, 'still where it was')

  -- Moved by you, it stays where you put it.
  H.press('G')
  H.eq(at(), 'oncy', 'you moved it')
  state.activity(H.plugin('alpha.nvim'), 'installing')
  becomes(plain, 'again')
  state.activity(H.plugin('alpha.nvim'), nil)
  state.activity(H.plugin('gamma'), nil)
  H.eq(at(), 'oncy', 'the cursor stays where you put it')

  events.emit('Installed', { names = names, failed = {}, ms = 1 })
  H.wait(function()
    return line_of('alpha.nvim'):find('● alpha.nvim .* → ') ~= nil
  end, 'alpha to turn: loaded, and how long: ' .. line_of('alpha.nvim'))
  becomes(plain, 'turned where it is')
  H.eq(at(), 'oncy', 'with the cursor on the same plugin')

  -- Over only once every plugin in it is in, whatever pep's install says. Then the rows turn one
  -- at a time, in the order they loaded: oncy, loaded in the batch, goes up to the others that
  -- did only at its turn. For four, 261ms each.
  local all = { 'alpha.nvim', 'beta.nvim', 'gamma', 'oncy' }
  local batch = require('pep.addons.ui.batch')
  events.emit('Installing', { names = all })
  for _, name in ipairs(all) do
    state.activity(H.plugin(name), 'installing')
  end
  becomes(plain, 'a batch of all four')
  H.wait(function()
    return at() == 'alpha.nvim'
  end, 'a new batch: the cursor follows it again')
  for _, name in ipairs({ 'alpha.nvim', 'beta.nvim', 'oncy' }) do
    state.activity(H.plugin(name), nil)
  end
  H.wait(function()
    return at() == 'gamma'
  end, 'the cursor on the one still not in')
  vim.cmd('doautocmd User OncyGo')
  H.wait(function()
    return H.plugin('oncy').state == 'loaded'
  end, 'oncy to load')
  vim.wait(200)
  becomes(plain, 'oncy loaded, but its row stays where it was')
  H.eq(line_of('oncy'):find('· installed oncy', 1, true) ~= nil, true, 'and says only that it is in')
  events.emit('Installed', { names = all, failed = {}, ms = 1 })
  vim.wait(300)
  H.eq({ batch.on(), batch.turning() }, { true, false }, 'one still installs: the batch is not over')
  becomes(plain, 'nor does any row turn')
  state.activity(H.plugin('gamma'), nil)
  local start, turned, left = vim.uv.hrtime(), {}, {}
  for _, name in ipairs(all) do
    left[name] = true
  end
  H.eq({ batch.on(), batch.turning() }, { false, true }, 'all in: over, and they turn')
  local visited, moved = {}, nil ---@type string[], string[]?
  -- When each turns, read where it is decided: the screen shows it at its next draw.
  H.wait(function()
    for name in pairs(left) do
      if not batch.hidden(name) then
        left[name] = nil
        turned[#turned + 1] = { name, (vim.uv.hrtime() - start) / 1e6 }
      end
    end
    local on = at()
    if on and on ~= visited[#visited] then
      visited[#visited + 1] = on
    end
    if left.oncy and not vim.deep_equal(layout(), plain) then
      moved = layout()
    end
    return next(left) == nil
  end, 'all of them to turn', 5000, 2)
  local loaded_order = { 'alpha.nvim', 'beta.nvim', 'oncy', 'gamma' }
  becomes(loaded_order, 'oncy up with the others that loaded')
  H.wait(function()
    return not table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('installed', 1, true)
      and line_of('gamma'):find('○ gamma', 1, true) ~= nil
  end, 'the screen to show them as they are now')
  H.eq(moved, nil, 'no row moved before oncy turned')
  H.eq(
    vim.tbl_map(function(t)
      return t[1]
    end, turned),
    loaded_order,
    'in the order they loaded'
  )
  -- From the last not in (gamma), up to the first to turn, then down with them as they do.
  if visited[1] == 'gamma' then
    table.remove(visited, 1)
  end
  H.eq(visited[1], 'alpha.nvim', 'the cursor on the one that turns first: ' .. table.concat(visited, ' '))
  local k = 0
  for _, name in ipairs(visited) do
    repeat
      k = k + 1
    until loaded_order[k] == name or k > #loaded_order
    H.eq(k <= #loaded_order, true, 'the cursor goes down with them: ' .. table.concat(visited, ' '))
  end
  local gaps = { turned[1][2], turned[2][2] - turned[1][2], turned[3][2] - turned[2][2], turned[4][2] - turned[3][2] }
  for i, gap in ipairs(gaps) do
    H.eq(gap >= 250, true, ('step %d took %.0fms, at least 250ms'):format(i, gap))
  end
  H.wait(function()
    return at() == 'alpha.nvim' and vim.fn.line('w0') == 1
  end, 'the cursor back on the first, from the top')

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
  becomes(loaded_order, 'updated: no group of its own')
end)
