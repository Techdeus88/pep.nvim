-- The drawer's sizes: half the screen as it opens, then three quarters, then all of it with
-- `=`, and back with `+`. The windows above have their heights back once it closes.
-- Step by step, as in ui_keys.lua: the keys are typed in Neovim's main loop.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local api = vim.api

pep.setup({
  confirm = false,
  addons = { ui = true },
  specs = { { { H.src('alpha.nvim'), load = 'now' }, { H.src('beta.nvim'), cmd = 'Beta' } } },
})

local co ---@type thread
---@param keys string
---@param ms? integer
local function typed(keys, ms)
  api.nvim_input(keys)
  vim.defer_fn(function()
    assert(coroutine.resume(co))
  end, ms or 400)
  coroutine.yield()
end

---@return integer[]
local function heights()
  return vim.tbl_map(api.nvim_win_get_height, api.nvim_tabpage_list_wins(0))
end

local function run()
  vim.o.columns, vim.o.lines, vim.o.cmdheight, vim.o.laststatus = 150, 41, 1, 3
  vim.o.splitkeep = 'screen'
  typed(':Pep<CR>')
  local win = api.nvim_get_current_win()
  local function at(rows, what)
    H.eq(api.nvim_win_get_height(win), rows, what)
    H.eq(vim.fn.line('w0'), 1, what .. ': from the first line on')
    H.eq(H.row_name(api.nvim_get_current_line()), 'alpha.nvim', what .. ': the cursor where it was')
  end
  at(20, 'half')
  typed('=')
  at(30, 'three quarters')
  typed('=')
  -- Not the command line and the status line; and the window above keeps a row, with the
  -- line between them.
  local all = 41 - 2 - 2
  at(all, 'all')
  typed('=')
  at(all, 'no more than that')
  typed('+')
  at(30, 'back to three quarters')
  typed('+')
  at(20, 'and half')
  typed('+')
  at(20, 'no less than that')
  typed('==')
  at(all, 'twice at once')
  typed('=', 20)
  typed('+', 20)
  typed('+')
  at(20, 'the last one counts')

  -- In every view, and it opens at half again.
  typed('<Tab>=')
  H.eq(api.nvim_win_get_height(win), 30, 'in Triggers')
  typed('<Tab>=')
  H.eq(api.nvim_win_get_height(win), all, 'in Logs')
  H.eq(vim.wo.winbar:find('=/+', 1, true) ~= nil, true, 'the bar says so')
  typed('=q')
  H.eq(api.nvim_win_is_valid(win), false, 'closes from there')

  -- The windows above.
  for _, equal in ipairs({ true, false }) do
    vim.o.equalalways = equal
    vim.cmd('silent! only | split | split | 1wincmd w | resize 20 | 2wincmd w | resize 6')
    local before = heights()
    typed(':Pep<CR>')
    win = api.nvim_get_current_win()
    H.eq(api.nvim_win_get_height(win), 20, 'half again')
    typed('==')
    H.eq(api.nvim_win_get_height(win), 41 - 2 - 6, 'all: three windows above, a row each')
    typed('q')
    H.eq(heights(), before, 'their heights are back')
    -- Not when they are not the same windows.
    typed(':Pep<CR>')
    typed('<C-w>k:close<CR>')
    typed(':Pep<CR>')
    H.eq(#heights(), 2, 'one closed meanwhile')
  end
end

api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    H.ready()
    vim.schedule(function()
      co = coroutine.create(function()
        local ok, err = xpcall(run, debug.traceback)
        if ok then
          io.stdout:write('pep: case done\n')
          vim.cmd('qa!')
        end
        io.stderr:write(tostring(err) .. '\n')
        vim.cmd('cq')
      end)
      assert(coroutine.resume(co))
    end)
  end,
})
