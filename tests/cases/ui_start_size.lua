-- The ui's `size` option: the drawer opens at 50, 75 or 100 percent of the screen, and `=`
-- and `+` go on from there. Anything else warns, and it opens at half.
-- Step by step, as in ui_size.lua: the keys are typed in Neovim's main loop.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local api = vim.api

pep.setup({
  confirm = false,
  addons = { ui = { size = 75 } },
  specs = { { { H.src('alpha.nvim'), load = 'now' } } },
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

local function run()
  vim.o.columns, vim.o.lines, vim.o.cmdheight, vim.o.laststatus = 150, 41, 1, 3
  vim.o.splitkeep = 'screen'
  -- Not the command line and the status line; and the window above keeps a row, with the
  -- line between them.
  local all = 41 - 2 - 2

  typed(':Pep<CR>')
  local win = api.nvim_get_current_win()
  H.eq(api.nvim_win_get_height(win), 30, '75: three quarters')
  typed('=')
  H.eq(api.nvim_win_get_height(win), all, 'then all of it')
  typed('++')
  H.eq(api.nvim_win_get_height(win), 20, 'and down to half')
  typed('q')

  pep.addon('ui', { size = 100 })
  typed(':Pep<CR>')
  win = api.nvim_get_current_win()
  H.eq(api.nvim_win_get_height(win), all, '100: all of it')
  typed('+')
  H.eq(api.nvim_win_get_height(win), 30, 'then three quarters')
  typed('q')

  pep.addon('ui', { size = 50 })
  typed(':Pep<CR>')
  H.eq(api.nvim_win_get_height(api.nvim_get_current_win()), 20, '50: half')
  typed('q')

  pep.addon('ui', true)
  typed(':Pep<CR>')
  H.eq(api.nvim_win_get_height(api.nvim_get_current_win()), 20, 'none: half')
  typed('q')

  pep.addon('ui', { size = 60 })
  typed(':Pep<CR>')
  H.eq(api.nvim_win_get_height(api.nvim_get_current_win()), 20, '60: half')
  typed('q')
  local warned = vim.tbl_filter(function(n)
    return n.level == vim.log.levels.WARN and n.msg:find('ui `size`', 1, true) ~= nil
  end, H.notes)
  H.eq(#warned, 1, '60: warned once')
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
