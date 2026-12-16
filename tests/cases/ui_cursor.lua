-- The drawer's cursor rests on plugins, on triggers with their groups and the plugins behind
-- them, and on lines of the log: never on the keys, the counts, a blank, or the details of a
-- plugin. Step by step, as in ui_keys.lua: the keys are typed in Neovim's main loop.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local api = vim.api

pep.setup({
  confirm = false,
  addons = { ui = true },
  specs = {
    {
      { H.src('alpha.nvim'), load = 'now' },
      { H.src('beta.nvim'), load = 'later' },
      { H.src('gamma'), cmd = { 'GammaGo', 'GammaStop' } },
      { H.src('entery'), ft = 'zig' },
    },
  },
})
-- A second line in the log, to move between.
require('pep.events').report('a line of its own')

local co ---@type thread
---@param keys string
---@param ms? integer
local function typed(keys, ms)
  api.nvim_input(keys)
  vim.defer_fn(function()
    assert(coroutine.resume(co))
  end, ms or 60)
  coroutine.yield()
end

--- The line under the cursor once `keys` are typed has this in it.
---@param keys string
---@param text string plain
---@param what string
local function on(keys, text, what)
  typed(keys)
  local line = api.nvim_get_current_line()
  H.eq({ line, line:find(text, 1, true) ~= nil }, { line, true }, what .. ': on ' .. text)
end

local function run()
  -- Too narrow for the keys on the bar: they are the first line.
  vim.o.columns, vim.o.lines, vim.o.scrolloff = 110, 60, 2
  H.wait(function()
    return H.plugin('beta.nvim').state == 'loaded'
  end, 'beta')
  H.forget_done()
  typed(':Pep<CR>', 400)

  on('', 'alpha.nvim', 'as it opens')
  on('k', 'alpha.nvim', 'nothing to go to above')
  on('gg', 'alpha.nvim', 'the first')
  H.eq(vim.fn.line('w0'), 1, 'with the lines above it in view')
  on('j', 'beta.nvim', 'one down')
  on('G', 'entery', 'the last')

  -- Past the details of one that is open.
  on('gg<CR>', 'alpha.nvim', 'opened')
  H.eq(api.nvim_buf_get_lines(0, 3, 4, false)[1]:find('tasks:') ~= nil, true, 'its details')
  on('j', 'beta.nvim', 'past its details')
  on('k', 'alpha.nvim', 'and back')
  on('4j', 'beta.nvim', 'into them from there')
  on('3k', 'alpha.nvim', 'or from below')
  on('G<CR>', 'entery', 'the last one opened')
  on('G', 'entery', 'stays on it')
  on('gg/tasks:<CR>', 'beta.nvim', 'a search that ends there')
  on('gg<CR>', 'alpha.nvim', 'closed')
  on('G<CR>', 'entery', 'closed as well')

  -- Selecting still takes what is in between.
  typed('gg<CR>Vj<Space>')
  H.eq(vim.wo.winbar:find('2 selected') ~= nil, true, 'in visual mode, past the details')
  typed('<Esc>gg<CR>')

  -- Triggers.
  on('<Tab>', 'Filetypes', 'Triggers')
  on('k', 'Filetypes', 'nothing above the first group')
  on('j', 'zig', 'a trigger')
  on('<CR>j', 'waiting entery', 'a plugin behind it')
  on('j', 'Commands', 'past the blank, the next group')
  on('k', 'waiting entery', 'and back')

  -- Profile: what ran, then Logs: every line.
  typed('<Tab><Tab>')
  local last = api.nvim_win_get_cursor(0)[1]
  H.eq(last, api.nvim_buf_line_count(0), 'Logs: at the end')
  typed('k')
  H.eq(api.nvim_win_get_cursor(0)[1], last - 1, 'a line up')

  -- Scrolled by, it stays on them too.
  typed('<Tab>')
  api.nvim_win_set_height(0, 5)
  for _, keys in ipairs({
    'gg',
    '<C-e>',
    '<C-e>',
    '<C-y>',
    '<C-d>',
    '<C-u>',
    '<CR>',
    '<C-e>',
    '<C-e>',
    '<C-d>',
    '<C-b>',
  }) do
    typed(keys)
    local line = api.nvim_get_current_line()
    H.eq({ line, H.row_name(line) ~= nil }, { line, true }, keys .. ': on a plugin')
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
