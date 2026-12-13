-- While the drawer is open pep prints nothing, and neither does vim.pack: no notification,
-- no progress. It is all kept, and a warning you have not read is counted on the Logs tab.
-- Closed, or with the ui off, you are told as ever. With the messages add-on and without.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

---@diagnostic disable-next-line: duplicate-set-field
vim.api.nvim_list_uis = function()
  return { {} }
end

-- What was printed. H.notes will not do: it has every report too, printed or not.
local notes, progress = {}, 0
local notify = vim.notify
---@diagnostic disable-next-line: duplicate-set-field
vim.notify = function(msg, ...)
  notes[#notes + 1] = msg
  return notify(msg, ...)
end
H.unreport()
---@param pattern string
---@return boolean
local function noted(pattern)
  return vim.iter(notes):any(function(msg) ---@param msg string
    return msg:find(pattern) ~= nil
  end)
end
local echo = vim.api.nvim_echo
---@diagnostic disable-next-line: duplicate-set-field
vim.api.nvim_echo = function(chunks, history, o)
  progress = progress + (o and o.kind == 'progress' and 1 or 0)
  return echo(chunks, history, o)
end

---@return string?
local function tabs()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.bo[buf].filetype == 'pep' then
      local line = {}
      local ns = vim.api.nvim_get_namespaces()
      for _, id in pairs(ns) do
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, id, 0, -1, { details = true })) do
          for _, chunk in ipairs(mark[4].virt_text or {}) do
            line[#line + 1] = chunk[1]
          end
        end
      end
      return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
        .. table.concat(line)
        .. vim.wo[win].winbar
    end
  end
end

pep.setup({ confirm = false, addons = { ui = true, messages = true }, specs = {} })

---@param name string
local function installs(name)
  notes, progress = {}, 0
  pep.add({ { H.src(name), cmd = 'Never' .. name:sub(1, 3) } })
  H.wait(function()
    local p = H.plugin(name)
    return p ~= nil and p.state == 'pending'
  end, name .. ' to install', 10000)
  vim.wait(100)
end

local function close()
  pep.close()
  H.wait(function()
    return tabs() == nil
  end, 'the drawer to close')
end

H.after_startup(function()
  installs('gamma')
  H.eq(tabs() ~= nil, true, 'the drawer opened')
  H.eq({ #notes, progress }, { 0, 0 }, 'and nothing was printed')
  H.eq(
    vim.iter(pep.messages()):any(function(m) ---@param m pep.Message
      return m.msg:find('^installed') ~= nil
    end),
    true,
    'but kept'
  )

  events.report('look at this', vim.log.levels.WARN)
  H.wait(function()
    return (tabs() or ''):find('▲1', 1, true) ~= nil
  end, 'the warning on the Logs tab')
  H.eq(#notes, 0, 'no notification for it')

  close()
  events.report('now you see me', vim.log.levels.WARN)
  H.wait(function()
    return noted('now you see me')
  end, 'a notification once it is closed')
  H.eq(noted('look at this'), false, 'and none for what it had shown')

  -- Without the messages add-on it is pep itself and vim.pack that keep quiet.
  pep.addon('messages', false)
  installs('opy')
  H.eq(tabs() ~= nil, true, 'the drawer opened again')
  H.eq({ #notes, progress }, { 0, 0 }, 'and nothing was printed, without messages')
  close()

  -- In another tabpage you cannot see it.
  pep.open()
  H.eq(events.on_screen(), true, 'open')
  vim.cmd.tabnew()
  H.eq(events.on_screen(), false, 'out of sight')
  vim.cmd.tabclose()
  H.eq(events.on_screen(), true, 'and back')
  close()
  H.eq(events.on_screen(), false, 'closed')

  pep.addon('ui', false)
  H.eq(events.has_screen(), false, 'nothing is left of it with the ui off')
  installs('oncy')
  H.eq(noted('^pep: installed'), true, 'the ui off: you are told')
end)
