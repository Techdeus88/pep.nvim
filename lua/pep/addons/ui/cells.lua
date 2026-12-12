-- Text in screen cells, for the ui add-on's rows.

local M = {}

---@class pep.Row one line of a view
---@field [integer] { [1]: string, [2]: string? } text and its highlight group
---@field plugin? pep.Plugin whose row it is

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

--- Parts in exactly `cells` together: the last that fits is cut, the rest left out.
---@param parts { [1]: string, [2]: string? }[]
---@param cells integer
---@return { [1]: string, [2]: string? }[]
function M.fit_all(parts, cells)
  local out, left = {}, cells
  for _, part in ipairs(parts) do
    if left <= 0 then
      break
    end
    local w = width(part[1])
    out[#out + 1] = w <= left and part or { M.fit(part[1], left), part[2] }
    left = left - math.min(w, left)
  end
  out[#out + 1] = { (' '):rep(left) }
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

--- A spinner as it is now.
---@return string
function M.spinner()
  return frames[math.floor(vim.uv.hrtime() / 8e7) % #frames + 1]
end

return M
