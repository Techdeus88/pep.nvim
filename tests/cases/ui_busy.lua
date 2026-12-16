-- Whatever pep does with a plugin is on its row for as long as it lasts: a word, and a bar,
-- with a percent where that is known.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local async = require('pep.async')
local events = require('pep.events')
local pep = require('pep')
local state = require('pep.state')

local src, dir = H.own('gamma')
pep.setup({
  confirm = false,
  addons = { ui = true },
  specs = {
    {
      { src, name = 'gamma', cmd = 'GammaGo' },
      { H.src('beta.nvim'), cmd = 'BetaGo' },
      {
        H.src('alpha.nvim'),
        cmd = 'AlphaGo',
        deps = { H.src('cmdy') },
        ---@async
        config = function()
          async.sleep(400)
        end,
      },
    },
  },
})

---@param name string
---@return string
local function row(name)
  for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if H.row_name(line) == name then
      return vim.trim(line)
    end
  end
  return ''
end
--- Its row says `word`, then ends with a bar, after `percent` or with none.
---@param line string
---@param word string
---@param percent? string
---@return boolean
local function says(line, word, percent)
  local took = line:match('^%S+ ' .. word .. ' .* → (.*)$')
  local bar = took and took:match(percent and '^' .. percent .. '%% (.+)$' or '^(.+)$')
  return bar ~= nil and bar:gsub('━', ''):gsub('╸', '') == '' and vim.api.nvim_strwidth(bar) >= 8
end

H.after_startup(function()
  H.forget_done()
  pep.open()
  local gamma = H.plugin('gamma')

  for _, columns in ipairs({ 120, 60 }) do
    vim.o.columns = columns
    for _, word in ipairs({ 'installing', 'updating', 'deleting', 'building', 'checking', 'getting' }) do
      state.activity(gamma, word)
      -- All that vim.pack installs are marked at once: those that wait their turn are at 0%.
      local first = word == 'installing' and '0' or nil
      H.wait(function()
        return says(row('gamma'), word, first)
      end, ('%s with a bar, %d wide: %s'):format(word, columns, row('gamma')))
      gamma.percent = 40
      H.wait(function()
        return says(row('gamma'), word, '40')
      end, ('%s at 40%%: %s'):format(word, row('gamma')))
    end
    state.activity(gamma, nil)
    H.wait(function()
      return row('gamma'):find('^○ gamma ') ~= nil and not row('gamma'):find('→')
    end, 'neither once it is over')
  end
  vim.o.columns = 120

  -- A load: its dependency and packadd are done, its config waits.
  vim.cmd('Pep load alpha.nvim')
  H.wait(function()
    return says(row('alpha.nvim'), 'loading', '50')
  end, 'loading: ' .. row('alpha.nvim'))
  H.wait(function()
    return row('alpha.nvim'):find('^● alpha') ~= nil
  end, 'loaded')

  local did = {} ---@type table<string, string[]>
  events.on('Activity', function(d)
    did[d.plugin.name] = did[d.plugin.name] or {}
    table.insert(did[d.plugin.name], d.to or '-')
  end)

  -- An update fetches every repo first, and that is on their rows too.
  H.commit(dir, 'two')
  vim.cmd('Pep! update')
  H.wait(function()
    return H.noted('^updated 1 plugin: gamma')
  end, 'the update')
  H.eq(did['beta.nvim'], { 'checking', '-' }, 'one with nothing new')
  H.eq(did.gamma, { 'checking', '-', 'updating', '-' }, 'one that moves')

  -- A get: of the one under the cursor, of those selected, of every one.
  ---@param keys string
  ---@param names string[]
  ---@param said string
  local function gets(keys, names, said)
    did = {}
    H.press(keys)
    H.wait(function()
      return H.noted(said)
    end, said)
    local want = {}
    for _, name in ipairs(names) do
      want[name] = { 'getting', '-' }
    end
    H.eq(did, want, keys)
  end
  local function go(name)
    for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if H.row_name(line) == name then
        return vim.api.nvim_win_set_cursor(0, { i, 0 })
      end
    end
  end
  go('gamma')
  gets('i', { 'gamma' }, '^got gamma: %x+, up to date · 1 branch · 0 tags · in ')
  go('gamma')
  H.press('<Space>')
  go('beta.nvim')
  H.press('<Space>')
  gets('i', { 'gamma', 'beta.nvim' }, '^got 2 plugins: beta.nvim, gamma · in ')
  gets('I', { 'gamma', 'beta.nvim', 'alpha.nvim', 'cmdy' }, '^got 4 plugins · in ')

  -- Its details have what it told.
  go('gamma')
  H.press('<CR>')
  local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
  H.eq({ text:find('target: +up to date') ~= nil, text:find('branches: +main') ~= nil }, { true, true }, text)
  H.press('<CR>')

  -- vim.pack holds Neovim as it deletes: the rows say so before it begins.
  local rm, seen = vim.fs.rm, {}
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.fs.rm = function(...)
    seen[#seen + 1] = says(row('gamma'), 'deleting') and says(row('beta.nvim'), 'deleting')
    return rm(...)
  end
  vim.cmd('Pep! del gamma beta.nvim')
  H.wait(function()
    return row('gamma'):find('^× deleted gamma') ~= nil
  end, 'deleted: ' .. row('gamma'))
  vim.fs.rm = rm
  H.eq(seen, { true, true }, 'deleting')
  H.eq({ gamma.activity, H.plugin('beta.nvim').activity }, {}, 'and over')
end)
