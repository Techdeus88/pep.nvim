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

  -- The counts after it are of all, and stay where they are.
  local function counts()
    local line = vim.iter(vim.api.nvim_buf_get_lines(0, 0, 3, false)):find(function(l)
      return l:find('‹') ~= nil
    end)
    local at = line:find('●', 1, true)
    return { vim.api.nvim_strwidth(line:sub(1, at - 1)), line:sub(at) }
  end
  local before = counts()
  H.press('h')
  H.eq(counts(), before, 'the rest of the line')
  H.press('l')

  -- One that loads stays a trigger plugin, and waits no longer. The cursor is on the first.
  H.eq(vim.api.nvim_get_current_line():find('gamma') ~= nil, true, 'the first')
  H.press('L')
  H.wait(function()
    return H.plugin('gamma').state == 'loaded'
  end, 'L to load it')
  H.wait(function()
    return vim.api.nvim_get_current_line():find('● gamma') ~= nil
  end, 'its row to say so')
  H.press('hhhh')
  is('Waiting 3', { 'cmdy', 'vimmy', 'broken.nvim' }, 'gone from here')

  -- What you selected and see no more is let go: the keys act on what you see.
  H.press('a')
  H.eq(vim.wo.winbar:find('3 selected', 1, true) ~= nil, true, 'all there is here')
  H.press('l')
  H.eq(vim.wo.winbar:find('selected', 1, true), nil, 'none of those is off')
  H.press('hh')
  is('All 9', all, 'all')
  H.press('a')
  H.press('l')
  H.eq(vim.wo.winbar:find('3 selected', 1, true) ~= nil, true, 'those still in view')
  H.press('L')
  H.wait(function()
    return shown() == 'Waiting 1'
  end, 'all of them to load')
  is('Waiting 1', { 'broken.nvim' }, 'one that failed has not loaded')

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
