-- Fuzzy picker with a preview: three floats laid out from one box. Replaces
-- vim.ui.select for this session. Type to filter, <C-n>/<C-p> move, <CR> picks, <Esc> cancels.
-- Needs Neovim 0.13. Run: :luafile doc/examples/ui/picker.lua

local api = vim.api
local ns = api.nvim_create_namespace('demo.picker')

---@diagnostic disable-next-line: duplicate-set-field
vim.ui.select = function(items, opts, on_choice)
  opts = opts or {}
  local text = opts.format_item or tostring
  local all = {}
  for i, item in ipairs(items) do
    all[i] = { idx = i, text = text(item) }
  end
  local shown, sel, done = all, 1, false

  local W, H = math.min(90, vim.o.columns - 4), math.min(16, vim.o.lines - 6)
  local top, left = math.floor((vim.o.lines - H) / 2) - 1, math.floor((vim.o.columns - W) / 2)
  local lw = opts.preview_item and math.floor(W * 0.45) or W
  local function pane(buf, enter, row, col, w, h, title)
    vim.bo[buf].bufhidden = 'wipe'
    return api.nvim_open_win(buf, enter, {
      relative = 'editor',
      row = top + row,
      col = left + col,
      width = w,
      height = h,
      style = 'minimal',
      border = 'rounded',
      title = title and (' %s '):format(title) or nil,
    })
  end
  local input, list = api.nvim_create_buf(false, true), api.nvim_create_buf(false, true)
  vim.bo[input].buftype = 'prompt'
  vim.fn.prompt_setprompt(input, '❯ ')
  local wins = {
    list = pane(list, false, 3, 0, lw, H - 3),
    input = pane(input, true, 0, 0, lw, 1, opts.prompt or 'Select'),
  }
  if opts.preview_item then
    wins.preview = pane(api.nvim_create_buf(false, true), false, 0, lw + 2, W - lw - 2, H, 'Preview')
  end
  vim.wo[wins.list].cursorline = true

  local function select_row(i)
    if #shown == 0 then
      return
    end
    sel = (i - 1) % #shown + 1
    api.nvim_win_set_cursor(wins.list, { sel, 0 })
    if wins.preview then
      local p = opts.preview_item(items[shown[sel].idx])
      if p and p.buf then
        api.nvim_win_set_buf(wins.preview, p.buf)
        api.nvim_win_set_cursor(wins.preview, p.pos or { 1, 0 })
      end
    end
  end

  local function filter()
    local query, pos = vim.fn.prompt_getinput(input), {}
    shown = all
    if query ~= '' then
      local r = vim.fn.matchfuzzypos(all, query, { key = 'text' })
      shown, pos = r[1], r[2]
    end
    api.nvim_buf_set_lines(
      list,
      0,
      -1,
      false,
      vim.tbl_map(function(e)
        return e.text
      end, shown)
    )
    api.nvim_buf_clear_namespace(list, ns, 0, -1)
    for row, cols in ipairs(pos) do
      for _, c in ipairs(cols) do
        -- matchfuzzypos counts characters, extmarks count bytes.
        local from, to = vim.fn.byteidx(shown[row].text, c), vim.fn.byteidx(shown[row].text, c + 1)
        api.nvim_buf_set_extmark(list, ns, row - 1, from, { end_col = to, hl_group = 'Special' })
      end
    end
    api.nvim_win_set_config(wins.input, { footer = (' %d/%d '):format(#shown, #all), footer_pos = 'right' })
    select_row(1)
  end

  local function finish(entry)
    if done then
      return
    end
    done = true
    vim.cmd.stopinsert()
    for _, w in pairs(wins) do
      pcall(api.nvim_win_close, w, true)
    end
    vim.schedule(function()
      if entry then
        on_choice(items[entry.idx], entry.idx)
      else
        on_choice(nil, nil)
      end
    end)
  end

  local function map(lhs, fn)
    vim.keymap.set({ 'i', 'n' }, lhs, fn, { buf = input, nowait = true })
  end
  map('<C-n>', function()
    select_row(sel + 1)
  end)
  map('<C-p>', function()
    select_row(sel - 1)
  end)
  map('<Down>', function()
    select_row(sel + 1)
  end)
  map('<Up>', function()
    select_row(sel - 1)
  end)
  map('<CR>', function()
    finish(shown[sel])
  end)
  map('<Esc>', function()
    finish()
  end)
  api.nvim_create_autocmd({ 'TextChangedI', 'TextChanged' }, { buf = input, callback = filter })
  api.nvim_create_autocmd('WinLeave', {
    buf = input,
    once = true,
    callback = function()
      finish()
    end,
  })
  filter()
  vim.cmd.startinsert()
end

vim.ui.select({ 'mini.nvim', 'nvim-treesitter', 'neogit', 'gitsigns.nvim' }, {
  prompt = 'Plugins',
  preview_item = function(name)
    local b = api.nvim_create_buf(false, true)
    vim.bo[b].bufhidden = 'wipe'
    api.nvim_buf_set_lines(b, 0, -1, false, { '# ' .. name, '', 'state: loaded' })
    return { buf = b }
  end,
}, function(choice)
  vim.g.demo_choice = choice
end)
