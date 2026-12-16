-- Text in screen cells, for the ui add-on's rows.

local M = {}

---@class pep.Row one line of a view
---@field [integer] { [1]: string, [2]: string? } text and its highlight group
---@field plugin? pep.Plugin whose row it is, or whose details it is one of
---@field head? true the plugin's own row
---@field id? string what it is, so the cursor stays on it as rows come and go
---@field n? integer its number, of those the view counts; shown with #
---@field skip? true the cursor never rests on it, though it has an id
---@field fold? string what <Enter> opens or closes here: the id of the row it hangs from
---@field hl? string the highlight group of the whole line
---@field open? boolean whether that is open now
---@field follow? integer the cursor goes here, as this row changes, until you move it; a new
---number is something new to follow, and follows again

---@class pep.Ctx what a view draws from
---@field width integer the window's
---@field selected table<string, true> plugins, by name
---@field filter integer which of the Plugins view's filters is on
---@field open table<string, boolean> what <Enter> opened or closed, by id
---@field at fun(p: pep.Plugin): pep.At? what its commit is called; nil while git is asked
---@field spans pep.ui.Span[] what ran, since the add-on came on
---@field pack fun(name: string): vim.pack.PlugData|false? what vim.pack lists of it; false: nothing;
---nil while it is busy

local width = vim.api.nvim_strwidth

--- `text` in exactly `cells`, cut with … when it is longer.
---@param text string
---@param cells integer
---@param right? boolean align it right
---@return string
function M.fit(text, cells, right)
  local w = width(text)
  if w > cells then
    text = vim.fn.strcharpart(text, 0, math.max(cells - 1, 0)) .. (cells > 0 and '…' or '')
    w = width(text)
  end
  local pad = (' '):rep(cells - w)
  return right and pad .. text or text .. pad
end

--- As many of the parts as fit in `cells`: the last that does is cut, the rest left out.
---@param parts { [1]: string, [2]: string? }[]
---@param cells integer
---@return { [1]: string, [2]: string? }[]
function M.clip(parts, cells)
  local out, left = {}, cells
  for _, part in ipairs(parts) do
    if left <= 0 then
      break
    end
    local w = width(part[1])
    out[#out + 1] = w <= left and part or { M.fit(part[1], left), part[2] }
    left = left - math.min(w, left)
  end
  return out
end

--- How many cells parts take.
---@param parts { [1]: string, [2]: string? }[]
---@return integer
function M.width(parts)
  local n = 0
  for _, part in ipairs(parts) do
    n = n + width(part[1])
  end
  return n
end

--- A thin bar of `cells`, filled to `share` by half a cell.
---@param share number 0 to 1
---@param cells integer
---@param hl string
---@return { [1]: string, [2]: string? }[]
function M.bar(share, cells, hl)
  local halves = math.floor(math.min(math.max(share, 0), 1) * cells * 2 + 0.5)
  local full, half = math.floor(halves / 2), halves % 2
  return {
    { ('━'):rep(full) .. (half == 1 and '╸' or ''), hl },
    { ('━'):rep(cells - full - half), 'PepTrack' },
  }
end

local frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

--- A bar as M.bar() for work that does not say how far it is: a lit part that goes to and
--- fro on it.
---@param cells integer
---@param hl string
---@return { [1]: string, [2]: string? }[]
function M.sweep(cells, hl)
  local lit = math.min(cells, math.max(2, math.floor(cells / 4)))
  local room = cells - lit
  local at = room > 0 and math.floor(vim.uv.hrtime() / 8e7) % (2 * room) or 0
  at = at > room and 2 * room - at or at
  return {
    { ('━'):rep(at), 'PepTrack' },
    { ('━'):rep(lit), hl },
    { ('━'):rep(room - at), 'PepTrack' },
  }
end

--- A spinner as it is now.
---@return string
function M.spinner()
  return frames[math.floor(vim.uv.hrtime() / 8e7) % #frames + 1]
end

return M
