-- The Plugins view's filters, gone through with h and l: which plugins each shows, in load
-- order, with how many those are; and that the other keys act on what you see.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

pep.setup({
  confirm = false,
  addons = { ui = true },
  specs = {
    {
      { H.src('gamma'), cmd = 'GammaGo' },
      { H.src('vimmy'), event = 'User VimmyGo', deps = { H.src('cmdy') } },
      { H.src('beta.nvim'), load = 'later' },
      { H.src('alpha.nvim'), load = 'now', deps = { H.src('opy') } },
      { H.src('broken.nvim'), event = 'User BrokenGo', opts = {} },
      { H.src('cargo'), cmd = 'CargoGo', cond = false },
      { H.src('oncy'), event = 'User OncyGo', enabled = false },
    },
  },
})

--- The filter, as the first line has it, and the plugins below it.
---@return string filter, string[] names
local function shown()
  local names, filter = {}, nil
  for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    filter = filter or line:match('^   h ‹ (.-) › l ')
    names[#names + 1] = H.row_name(line)
  end
  return filter, names
end
---@param filter string
---@param names string[]
---@param what string
local function is(filter, names, what)
  local f, n = shown()
  H.eq({ f, n }, { filter, names }, what)
end

H.after_startup(function()
  H.wait(function()
    return H.plugin('beta.nvim').state == 'loaded'
  end, 'startup')
  vim.o.columns, vim.o.lines = 140, 50
  pep.open()

  local all = { 'opy', 'alpha.nvim', 'beta.nvim', 'gamma', 'cmdy', 'vimmy', 'broken.nvim', 'cargo', 'oncy' }
  is('All 9', all, 'it opens with all')
  H.press('l')
  is('Loaded 3', { 'opy', 'alpha.nvim', 'beta.nvim' }, 'those loaded')
  H.press('l')
  is('Waiting 4', { 'gamma', 'cmdy', 'vimmy', 'broken.nvim' }, 'those not loaded')
  H.press('l')
  is('Off 2', { 'cargo', 'oncy' }, 'cond = false, then enabled = false')
  H.press('l')
  is('Now 2', { 'opy', 'alpha.nvim' }, 'with what those need')
  H.press('l')
  is('Later 1', { 'beta.nvim' }, 'after startup')
  H.press('l')
  is('Trigger 4', { 'gamma', 'cmdy', 'vimmy', 'broken.nvim' }, 'and by a trigger')
  H.press('l')
  is('All 9', all, 'around')
  H.press('h')
  is('Trigger 4', { 'gamma', 'cmdy', 'vimmy', 'broken.nvim' }, 'and back')

  -- Each plugin is in one of Loaded, Waiting and Off, and in one of Now, Later, Trigger and Off.
  local n = {} ---@type table<string, integer>
  for _ = 1, 7 do
    local name, count = shown():match('^(%a+) (%d+)$')
    n[name] = tonumber(count)
    H.eq(#select(2, shown()), n[name], name .. ': as many rows')
    H.press('l')
  end
  H.eq({ n.Loaded + n.Waiting + n.Off, n.Now + n.Later + n.Trigger + n.Off }, { n.All, n.All }, 'none left out')
  local line = vim.api.nvim_buf_get_lines(0, 0, 3, false)[2]
  H.eq(line:match('›%s+l%s*(.*)$'), '', 'the filters say how many: no counts beside them')

  -- What you selected and see no more is let go: the keys act on what you see.
  H.press('a')
  H.eq(vim.wo.winbar:find('4 selected', 1, true) ~= nil, true, 'all there is here')
  H.press('hh')
  H.eq(vim.wo.winbar:find('selected', 1, true), nil, 'none of those loads at startup')
  H.press('lll')
  is('All 9', all, 'all')
  H.press('a')
  H.press('ll')
  H.eq(vim.wo.winbar:find('selected', 1, true), nil, 'gone on the way, by Loaded')
  H.press('hhh')
  is('Trigger 4', { 'gamma', 'cmdy', 'vimmy', 'broken.nvim' }, 'back')

  -- Those loaded come first, in the order they did; the cursor stays on its plugin.
  H.eq(vim.api.nvim_get_current_line():find('gamma') ~= nil, true, 'the first')
  vim.cmd('doautocmd User VimmyGo')
  H.wait(function()
    return shown() == 'Trigger 4' and vim.deep_equal(select(2, shown()), { 'cmdy', 'vimmy', 'gamma', 'broken.nvim' })
  end, 'the loaded ones to come first')
  H.eq(vim.api.nvim_get_current_line():find('gamma') ~= nil, true, 'the cursor went with it')
  H.press('l')
  is(
    'All 9',
    { 'opy', 'alpha.nvim', 'beta.nvim', 'cmdy', 'vimmy', 'gamma', 'broken.nvim', 'cargo', 'oncy' },
    'here too'
  )

  -- Waiting, a, L: one that loads is gone from there; one that failed has not loaded.
  H.press('ll')
  is('Waiting 2', { 'gamma', 'broken.nvim' }, 'those left')
  H.press('a')
  H.press('L')
  H.wait(function()
    return shown() == 'Waiting 1' and H.plugin('broken.nvim').state == 'failed'
  end, 'both to load')
  is('Waiting 1', { 'broken.nvim' }, 'the one that failed')
  H.eq(vim.api.nvim_buf_get_lines(0, 1, 2, false)[1]:find('✗ 1 failed', 1, true) ~= nil, true, 'still told of')

  -- With none to show it says so, and the keys find nothing.
  H.plugin('broken.nvim').state = 'loaded'
  H.press('lh')
  is('Waiting 0', {}, 'none')
  H.eq(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('None waits') ~= nil, true, 'it says so')
  H.press('a')
  H.press('L')
  H.press('<Space>')
  H.press('<CR>')
  H.press('l')
  is('Off 2', { 'cargo', 'oncy' }, 'and goes on')

  -- The filter stays as you look at another view, where h and l go left and right.
  H.press('<Tab>')
  H.press('3l')
  H.eq(vim.api.nvim_win_get_cursor(0)[2] > 0, true, 'right')
  H.press('3h')
  H.eq(vim.api.nvim_win_get_cursor(0)[2], 0, 'left')
  H.press('<S-Tab>')
  is('Off 2', { 'cargo', 'oncy' }, 'as it was')
end)
