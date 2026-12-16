-- The ui add-on: a drawer at the bottom of the screen that shows, as it happens, what pep
-- does with your plugins. Four views: Plugins, Triggers, Profile and Logs.
--   :Pep                       open it, or close it
--   pep.open(), pep.close(), pep.toggle()
--
-- Opened by you, it also asks for a check for updates, if something offers one: whether that
-- fetches is up to how old the last one is.
--
-- It opens by itself when pep installs plugins that are missing, so you can watch; you
-- stay in the window you are in. Closed, it only waits for that, and no more of it than
-- this file and recent.lua is loaded until it opens first: until then it also notes when each
-- part of startup and of each load ran, for the Profile view, and what pep just finished with
-- each plugin, for the top of the Plugins view. Its keys are in drawer.lua; its colors, which
-- you can set, in colors.lua.

local async = require('pep.async')
local events = require('pep.events')
local recent = require('pep.addons.ui.recent')

---@class pep.Api
---@field open? fun() open pep's drawer, or go to it
---@field close? fun()
---@field toggle? fun()

---@async
---@param me pep.Me
return function(me)
  local drawer ---@type pep.Drawer?
  recent.start(me)

  -- What ran and when, for the Profile view. Run inside each emit, not read later: a Run says
  -- only how long it took, so it began that long before now.
  local spans = {} ---@type pep.ui.Span[]
  for event, kind in pairs({ Phase = 'phase', Step = 'step', Run = 'run' }) do
    me.defer(events.on(event, function(d)
      local ns = math.floor(d.ms * 1e6)
      local from = d.start or vim.uv.hrtime() - ns
      local p = d.plugin
      local ok, opts = false, nil
      if p and d.name == 'packadd' and type(p.data.opts) == 'table' then
        -- As they are before its setup() has them: some plugins write into what they get.
        ok, opts = pcall(vim.deepcopy, p.data.opts)
      end
      spans[#spans + 1] = {
        kind = kind,
        name = d.name or d.where,
        from = from,
        to = from + ns,
        ok = d.ok ~= false,
        plugin = p,
        when = d.when,
        opts = ok and opts or nil,
      }
    end))
  end

  local function open()
    if drawer and not drawer.closed then
      drawer.focus()
    else
      recent.opened()
      drawer = require('pep.addons.ui.drawer').open(me, true, spans)
      local pep = require('pep')
      if pep.check then
        pep.check(nil, { due = true })
      end
    end
  end
  local function close()
    if drawer and not drawer.closed then
      drawer.close()
    end
  end
  local function toggle()
    if drawer and not drawer.closed then
      close()
    else
      open()
    end
  end

  -- What pep does shows in the drawer while that is open: nothing is printed beside it.
  me.defer(events.screen(function()
    return drawer ~= nil and drawer.visible()
  end))
  me.offer('open', open)
  me.offer('close', close)
  me.offer('toggle', toggle)
  me.command('', { run = toggle })
  me.defer(function()
    if drawer then
      drawer.finish()
    end
  end)

  -- `Installing` comes before vim.pack asks whether to; a plugin is at `installing` only
  -- after your yes. Once for each batch: closed while it runs, it stays closed.
  local batch, opened = false, false
  local installs = events.stream({ 'Installing', 'Activity', 'Installed' })
  me.defer(installs.close)
  while true do
    local item = installs.next()
    if not item then
      return
    end
    -- During init.lua there is nothing to open it on; by the end of that it may be over.
    async.entered(false)
    local began = false
    while item do
      if item[1] == 'Activity' then
        began = began or item[2].to == 'installing'
      else
        batch, opened, began = item[1] == 'Installing', false, false
      end
      item = installs.take()
    end
    if began and batch and not opened then
      opened = true
      local shown = drawer and not drawer.closed
      if not shown and #vim.api.nvim_list_uis() > 0 and vim.fn.getcmdwintype() == '' then
        recent.opened()
        drawer = require('pep.addons.ui.drawer').open(me, false, spans)
      end
    end
  end
end
