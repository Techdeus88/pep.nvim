-- The ui add-on: a drawer at the bottom of the screen that shows, as it happens, what pep
-- does with your plugins. Two views: Plugins and Logs.
--   :Pep                       open it, or close it
--   pep.open(), pep.close(), pep.toggle()
--
-- Nothing runs while it is closed, and no more of it than this file is loaded until it
-- opens first. Its keys are in drawer.lua; its colors, which you can set, in colors.lua.

---@class pep.Api
---@field open? fun() open pep's drawer, or go to it
---@field close? fun()
---@field toggle? fun()

---@async
---@param me pep.Me
return function(me)
  local drawer ---@type pep.Drawer?

  local function open()
    if drawer and not drawer.closed then
      drawer.focus()
    else
      drawer = require('pep.addons.ui.drawer').open(me)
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

  me.offer('open', open)
  me.offer('close', close)
  me.offer('toggle', toggle)
  me.command('', { run = toggle })
  me.defer(function()
    if drawer then
      drawer.finish()
    end
  end)
end
