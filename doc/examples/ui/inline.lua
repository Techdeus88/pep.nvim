-- Inline suggestion: a spinner, then a diff drawn in the text with extmarks, no window.
-- Start it on a line of code. <Tab> accepts, <Esc> dismisses, while it shows.
-- Needs Neovim 0.13. Run: :luafile doc/examples/ui/inline.lua

local api = vim.api
local ns = api.nvim_create_namespace('demo.inline')
local buf, row = api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)[1] - 1
local old = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
local new = { '-- Suggested by the demo', (old:gsub('print', 'vim.print')) }
local frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

local function finish(accept)
  local at = api.nvim_buf_get_extmark_by_id(buf, ns, 1)[1]
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, lhs in ipairs({ '<Tab>', '<Esc>' }) do
    vim.keymap.del('n', lhs, { buf = buf })
  end
  if accept then
    api.nvim_buf_set_lines(buf, at, at + 1, false, new)
    vim.hl.range(buf, ns, 'DiffAdd', { at, 0 }, { at + #new - 1, -1 }, { timeout = 300 })
  end
end

local function suggest()
  local at = api.nvim_buf_get_extmark_by_id(buf, ns, 1)[1]
  local virt = {}
  for i, l in ipairs(new) do
    virt[i] = { { l, 'DiffAdd' }, { '', 'DiffAdd' } } -- an empty last chunk fills the row (0.13)
  end
  virt[#virt + 1] =
    { { ' <Tab> ', 'PmenuSel' }, { ' accept  ', 'Comment' }, { ' <Esc> ', 'PmenuSel' }, { ' dismiss', 'Comment' } }
  api.nvim_buf_set_extmark(buf, ns, at, 0, {
    id = 1,
    line_hl_group = 'DiffDelete',
    virt_lines = virt,
    virt_lines_overflow = 'wrap',
  })
  vim.keymap.set('n', '<Tab>', function()
    finish(true)
  end, { buf = buf })
  vim.keymap.set('n', '<Esc>', function()
    finish(false)
  end, { buf = buf })
end

-- The mark moves with the text, so reuse its position rather than `row`.
api.nvim_buf_set_extmark(buf, ns, row, 0, { id = 1 })
---@async
local function run()
  for i = 1, 12 do
    if not api.nvim_buf_is_valid(buf) then
      return
    end
    local at = api.nvim_buf_get_extmark_by_id(buf, ns, 1)[1]
    local frame = frames[(i - 1) % #frames + 1]
    api.nvim_buf_set_extmark(buf, ns, at, 0, { id = 1, virt_text = { { frame .. ' thinking', 'Comment' } } })
    vim.async.sleep(80)
  end
  suggest()
end
vim.async.run(run)
