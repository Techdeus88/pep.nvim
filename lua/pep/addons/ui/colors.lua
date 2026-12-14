-- The ui add-on's colors, made from your colorscheme's, so they fit any. Each is a
-- highlight group of its own, set as a default: define one yourself and yours stays.

local api = vim.api

local M = {}

---@param name string
---@return vim.api.keyset.get_hl_info
local function group(name)
  return api.nvim_get_hl(0, { name = name, link = false })
end

--- `share` of `top` over `base`, channel by channel.
---@param top integer
---@param base integer
---@param share number
---@return integer
local function mix(top, base, share)
  local res = 0
  for _, unit in ipairs({ 0x10000, 0x100, 1 }) do
    local a, b = math.floor(top / unit) % 256, math.floor(base / unit) % 256
    res = res + math.floor(a * share + b * (1 - share) + 0.5) * unit
  end
  return res
end

--- Whether two colors are told apart at a glance.
---@param a integer
---@param b integer
---@param by integer how far, of 441 from black to white
---@return boolean
local function apart(a, b, by)
  local sum = 0
  for _, unit in ipairs({ 0x10000, 0x100, 1 }) do
    sum = sum + (math.floor(a / unit) % 256 - math.floor(b / unit) % 256) ^ 2
  end
  return sum > by ^ 2
end

--- Set every group. Again after a colorscheme, which clears them.
function M.set()
  local dark = vim.o.background == 'dark'
  local normal = group('Normal')
  local fg = normal.fg or (dark and 0xe0e0e0 or 0x202020)
  local bg = normal.bg or (dark and 0x16161a or 0xf6f6f6)

  -- So no two things share a color, and nothing looks like a failure that is none.
  -- Red keeps the most distance.
  local taken, failure = { fg }, nil

  --- The color of the first of these groups whose color is not taken yet; `otherwise`
  --- when all are.
  ---@param otherwise integer
  ---@param ... string
  ---@return integer color, integer? cterm
  local function from(otherwise, ...)
    for _, name in ipairs({ ... }) do
      local g = group(name)
      local free = g.fg ~= nil
        and vim.iter(taken):all(function(c) ---@param c integer
          return apart(c, g.fg, c == failure and 130 or 60)
        end)
      if free then
        taken[#taken + 1] = g.fg
        return g.fg, g.ctermfg
      end
    end
    taken[#taken + 1] = otherwise
    return otherwise
  end

  ---@param name string
  ---@param def vim.api.keyset.highlight
  local function set(name, def)
    def.default = true
    api.nvim_set_hl(0, name, def)
  end

  local green, cgreen = from(dark and 0x8fd694 or 0x2f7d32, 'DiagnosticOk', 'String')
  local blue, cblue = from(dark and 0x7fb4ff or 0x1f5fbf, 'DiagnosticInfo', 'Function', 'Identifier')
  local gold, cgold = from(dark and 0xf2b84b or 0x9a6700, 'DiagnosticWarn', 'Type')
  local red, cred = from(dark and 0xf0716b or 0xb3261e, 'DiagnosticError', 'ErrorMsg')
  failure = red
  local violet, cviolet = from(dark and 0xc49bf0 or 0x7a3fb5, 'Keyword', 'Statement', 'Constant', 'PreProc')
  local aqua, caqua = from(dark and 0x7fd1c7 or 0x1b7f79, 'PreProc', 'DiagnosticHint', 'Special', 'Type')
  local orange, corange = from(dark and 0xe8956b or 0xa8501c, 'Number', 'Special', 'Constant', 'Type')
  local muted, dim, faint = mix(fg, bg, 0.55), mix(fg, bg, 0.38), mix(fg, bg, 0.16)

  -- The panel: a shade off your background, or none where yours shows the terminal's.
  local panel = normal.bg and mix(fg, bg, 0.035) or nil
  set('PepNormal', { fg = fg, bg = panel, ctermfg = normal.ctermfg })
  set('PepBar', { fg = muted, bg = mix(fg, bg, 0.08), ctermfg = 8 })
  set('PepAlert', { fg = red, bg = mix(fg, bg, 0.08), bold = true, ctermfg = cred })
  -- Behind a line of keys: no fg, which would color them too.
  set('PepBarLine', { bg = mix(fg, bg, 0.08) })
  set('PepBrand', { fg = bg, bg = green, bold = true, ctermfg = 0, ctermbg = cgreen or 2 })
  set('PepTab', { fg = muted, bg = mix(fg, bg, 0.08), ctermfg = 8 })
  set('PepTabActive', { fg = fg, bg = mix(green, bg, 0.22), bold = true, ctermfg = cgreen, cterm = { reverse = true } })
  set('PepStartup', { fg = bg, bg = gold, bold = true, ctermfg = 0, ctermbg = cgold or 3 })
  set('PepKey', { fg = gold, bg = mix(fg, bg, 0.08), bold = true, ctermfg = cgold })

  -- Rows.
  set('PepRowCursor', { bg = mix(green, bg, 0.16), bold = true, ctermbg = 8 })
  set('PepRowSelected', { bg = mix(blue, bg, 0.14), ctermbg = 8 })
  set('PepCursorEdge', { fg = green, bg = mix(green, bg, 0.16), ctermfg = cgreen })
  set('PepMark', { fg = blue, bold = true, ctermfg = cblue })
  set('PepName', { fg = fg, bold = true, ctermfg = normal.ctermfg })
  set('PepNameWaiting', { fg = mix(fg, bg, 0.8), ctermfg = normal.ctermfg })
  set('PepText', { fg = muted, ctermfg = 8 })
  set('PepDim', { fg = dim, italic = true, ctermfg = 8 })
  set('PepTrack', { fg = faint, ctermfg = 8 })
  set('PepCommit', { fg = mix(violet, bg, 0.75), ctermfg = cviolet })
  set('PepUpdate', { fg = gold, bold = true, ctermfg = cgold })

  -- States.
  set('PepLoaded', { fg = green, ctermfg = cgreen })
  set('PepWaiting', { fg = muted, ctermfg = 8 })
  set('PepBusy', { fg = blue, bold = true, ctermfg = cblue })
  set('PepFailed', { fg = red, bold = true, ctermfg = cred })
  set('PepOff', { fg = dim, ctermfg = 8 })
  set('PepOffName', { fg = dim, strikethrough = true, ctermfg = 8 })
  set('PepCond', { fg = mix(violet, bg, 0.6), ctermfg = cviolet })
  set('PepCondName', { fg = muted, italic = true, ctermfg = 8 })

  -- The Triggers view: a group of them, and what still waits.
  set('PepSection', { fg = orange, bold = true, ctermfg = corange })
  set('PepReady', { fg = mix(green, bg, 0.65), ctermfg = cgreen })

  -- What loads a plugin, and the one that did.
  for name, c in pairs({
    Now = { green, cgreen },
    Later = { blue, cblue },
    Cmd = { violet, cviolet },
    Keys = { aqua, caqua },
    Event = { gold, cgold },
    Ft = { orange, corange },
    Dep = { muted, 8 },
  }) do
    set('Pep' .. name, { fg = c[1], ctermfg = c[2] })
  end
  set('PepFired', { fg = mix(gold, fg, 0.35), bold = true, underline = true, ctermfg = cgold })

  -- The Profile view: the parts of a load, pep around them, and functions of yours.
  for name, c in pairs({
    Init = { violet, cviolet },
    Packadd = { blue, cblue },
    Opts = { aqua, caqua },
    Config = { gold, cgold },
    After = { orange, corange },
    Pep = { dim, 8 },
    Run = { green, cgreen },
  }) do
    set('PepSpan' .. name, { fg = c[1], ctermfg = c[2] })
  end

  -- How long a load took.
  set('PepFast', { fg = green, ctermfg = cgreen })
  set('PepMedium', { fg = gold, ctermfg = cgold })
  set('PepSlow', { fg = red, ctermfg = cred })
end

return M
