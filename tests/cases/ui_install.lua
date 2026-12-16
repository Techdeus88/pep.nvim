-- The drawer opens by itself when pep installs what is missing, without taking you to it.
-- Not before you said yes, not again once you closed it, not where there is no screen, and
-- not for an install that was over before it could.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

-- Headless Neovim has no UI; pretend, and send UIEnter by hand.
local uis = {}
---@diagnostic disable-next-line: duplicate-set-field
vim.api.nvim_list_uis = function()
  return uis
end

---@return integer?
local function drawer()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'pep' then
      return win
    end
  end
end

-- Installs during init.lua: no UI is coming.
pep.setup({ confirm = false, addons = { ui = true }, specs = { { { H.src('alpha.nvim'), load = 'now' } } } })
H.ready()
uis = { {} }

---@param name string
local function installs(name)
  pep.add({ { H.src(name), cmd = 'Never' .. name:sub(1, 3) } })
  H.wait(function()
    local p = H.plugin(name)
    return p ~= nil and p.state == 'pending'
  end, name .. ' to install', 10000)
  vim.wait(50)
end

H.after_startup(function()
  vim.wait(50)
  H.eq(drawer(), nil, 'an install that is over opens nothing')

  local main = vim.api.nvim_get_current_win()
  vim.api.nvim_create_autocmd('FileType', {
    pattern = 'pep',
    callback = function()
      vim.wo.number = true
    end,
  })
  installs('gamma')
  local win = drawer()
  H.eq(win ~= nil, true, 'an install opens it')
  H.eq(vim.api.nvim_get_current_win(), main, 'and you stay where you are')
  H.eq({ vim.wo[win].number, vim.wo[main].number }, { true, false }, 'what you set for `pep` is on the drawer')
  local function text()
    return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win or 0), 0, -1, false), '\n')
  end
  -- Installed, then, a beat later, as it is now.
  H.wait(function()
    return text():find('○ gamma') ~= nil
  end, 'what it installed: ' .. text())

  installs('opy')
  H.eq(drawer(), win, 'the next install uses the same one')
  vim.cmd('Pep')
  H.wait(function()
    return drawer() == nil
  end, ':Pep to close it, from another window')

  -- vim.pack asks between these two.
  local p = H.plugin('opy')
  events.emit('Installing', { names = { 'opy' } })
  vim.wait(50)
  H.eq(drawer(), nil, 'not while vim.pack asks')
  events.emit('Activity', { plugin = p, to = 'installing' })
  H.wait(function()
    return drawer() ~= nil
  end, 'it to open after the yes')
  pep.close()
  H.wait(function()
    return drawer() == nil
  end, 'it to close')
  events.emit('Activity', { plugin = p, to = 'installing' })
  vim.wait(50)
  H.eq(drawer(), nil, 'closed during an install, it stays closed')
  events.emit('Installed', { names = { 'opy' }, failed = {}, ms = 1 })

  uis = {}
  installs('oncy')
  H.eq(drawer(), nil, 'never without a screen')
  uis = { {} }
  pep.addon('ui', false)
  installs('entery')
  H.eq(drawer(), nil, 'nor with the add-on off')
end)
