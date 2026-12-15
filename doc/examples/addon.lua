-- An add-on of your own: a line in the bottom right corner that says what loaded last.
-- Copy it to lua/my/loaded.lua in your config, then
--
--   require('pep').setup({ addons = { loaded = 'my.loaded' } })
--   require('pep').setup({ addons = { loaded = { use = 'my.loaded', stay = 3000 } } })
--
-- or turn it on and off while Neovim runs: require('pep').addon('loaded', false)
--
-- An add-on is one async function. While it is on it is one running task, and what it sets
-- up through `me` goes when it ends. What else there is, from lua/pep/addon.lua:
--
--   me.answer('Ask', fn)    ask pep's questions your own way; fn may wait, and returns the answer
--   me.answer('Report', fn) show what pep reports; fn must not wait
--   me.offer('name', fn)    adds require('pep').name()
--   me.task('name', fn)     work beside this loop, which an error in it does not end
--
-- The names of all events, and what each carries, are in lua/pep/events.lua.

local async = require('pep.async')

---@async
---@param me pep.Me
---@param opts { stay?: integer } how long the line stays, in ms
return function(me, opts)
  local buf = vim.api.nvim_create_buf(false, true)
  local win ---@type integer?
  local history = {} ---@type string[]
  local hiding ---@type vim.async.Task?

  local function hide()
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    win = nil
  end
  me.defer(function()
    hide()
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  ---@param text string
  local function show(text)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { text })
    local config = {
      relative = 'editor',
      anchor = 'SE',
      row = vim.o.lines - vim.o.cmdheight - 1,
      col = vim.o.columns,
      width = vim.api.nvim_strwidth(text),
      height = 1,
      style = 'minimal',
      focusable = false,
    }
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_set_config(win, config)
    else
      win = vim.api.nvim_open_win(buf, false, config)
    end
    -- Hide it later, counting from the last one.
    if hiding then
      hiding:close()
    end
    hiding = me.task(
      'hide',
      ---@async
      function()
        async.sleep(opts.stay or 1500)
        hide()
      end
    )
  end

  -- :Pep loaded
  me.command('loaded', {
    run = function()
      vim.print(history)
    end,
  })

  for _, d in me.events('Load') do
    local text = (' %s · %s · %.1f ms '):format(d.plugin.name, d.reason, d.ms.packadd + d.ms.config)
    history[#history + 1] = text
    show(text)
  end
end
