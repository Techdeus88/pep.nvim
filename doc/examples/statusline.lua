-- pep in your statusline. Each block stands alone: copy the one for the bar you use.
--
-- There are three components. Use any of them, in any order:
--
--   pep.components.status()     installing 3/12, updating neogit, ⠹ building telescope-fzf
--   pep.components.progress()   ███▏        31%
--   pep.components.updates()    ↑ 3
--
-- Each is empty when it has nothing to say. pep redraws the bars while it works, so none of
-- these needs a timer. They come from pep's `components` add-on, which is on unless you turn
-- it off: set your bar after pep's setup(). Options, here or in setup():
--   hl       the component's highlight group
--   width    progress: the meter's cells (10; 0 for none)
--   icon     updates: what stands before the number (↑)
--
--   addons = { components = { updates = false, progress = { width = 6 } } }

-- Plain 'statusline' ----------------------------------------------------------
-- %{%...%}, not %{...}: the text has statusline items of its own.

vim.o.statusline = ' %f %m%='
  .. "%{%v:lua.require'pep'.components.status()%} "
  .. "%{%v:lua.require'pep'.components.progress({'hl': 'DiagnosticInfo'})%} "
  .. "%{%v:lua.require'pep'.components.updates({'hl': 'DiagnosticWarn'})%} %l:%c "

-- A statusline you build in Lua -----------------------------------------------
-- Skip those that are empty, for no stray gaps.

function _G.my_statusline()
  local parts = { ' %f %m%=' }
  local pep = require('pep').components
  for _, text in ipairs({ pep.status(), pep.progress({ width = 8 }), pep.updates() }) do
    if text ~= '' then
      parts[#parts + 1] = text
    end
  end
  parts[#parts + 1] = '%l:%c '
  return table.concat(parts, ' ')
end
vim.o.statusline = '%!v:lua.my_statusline()'

-- lualine ---------------------------------------------------------------------
-- In a function of your own: lualine passes its components arguments.

local has_lualine, lualine = pcall(require, 'lualine')
if has_lualine then
  lualine.setup({
    sections = {
      lualine_x = {
        function()
          return require('pep').components.status()
        end,
        function()
          return require('pep').components.progress()
        end,
        function()
          return require('pep').components.updates()
        end,
        'filetype',
      },
    },
  })
end

-- heirline --------------------------------------------------------------------

local Pep = {
  condition = function()
    return require('pep').progress() ~= nil
  end,
  provider = function()
    local pep = require('pep').components
    return (' %s %s '):format(pep.status(), pep.progress())
  end,
  hl = 'DiagnosticInfo',
}
local has_heirline, heirline = pcall(require, 'heirline')
if has_heirline then
  heirline.setup({ statusline = { { provider = ' %f %m%=' }, Pep, { provider = '%l:%c ' } } })
end

-- mini.statusline -------------------------------------------------------------

local has_mini, mini = pcall(require, 'mini.statusline')
if has_mini then
  mini.setup({
    content = {
      active = function()
        local mode, mode_hl = mini.section_mode({ trunc_width = 120 })
        local pep = require('pep').components
        return mini.combine_groups({
          { hl = mode_hl, strings = { mode } },
          { hl = 'MiniStatuslineFilename', strings = { mini.section_filename({ trunc_width = 140 }) } },
          '%=',
          { hl = 'MiniStatuslineFileinfo', strings = { pep.status(), pep.progress(), pep.updates() } },
          { hl = mode_hl, strings = { mini.section_location({ trunc_width = 75 }) } },
        })
      end,
    },
  })
end

-- Your own look ---------------------------------------------------------------
-- pep.progress() is the data behind it: kind, done, total, percent? and names.

function _G.my_pep()
  local p = require('pep').progress()
  if not p then
    return ''
  end
  local icon = ({ installing = '↓', updating = '↑', building = '⚒', deleting = '×', checking = '?' })[p.kind]
  return ('%s %s%s'):format(icon, table.concat(p.names, ', '), p.percent and (' %d%%%%'):format(p.percent) or '')
end
vim.o.winbar = '%{%v:lua.my_pep()%}'
