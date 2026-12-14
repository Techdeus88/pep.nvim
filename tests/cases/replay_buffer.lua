-- The autocmds a plugin brings, run for the event that loaded it: in the buffer the event
-- was about, though another is current by then; not at all for a file that is gone; and in
-- the current buffer they may show another one, as a dashboard or a file tree does.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local api = vim.api

local ran = {}
local function notes(how)
  return function(ev)
    ran[#ran + 1] = { how, ev and api.nvim_buf_is_valid(ev.buf), api.nvim_get_current_buf() }
  end
end
local ready = {} ---@type table<string, boolean>
---@param name string
local function slow(name)
  -- A config that awaits: the event is over, and you may be elsewhere, once it is done.
  return function()
    vim.async.await(function(done)
      local timer = assert(vim.uv.new_timer())
      timer:start(
        10,
        10,
        vim.schedule_wrap(function()
          if ready[name] and not timer:is_closing() then
            timer:close()
            done()
          end
        end)
      )
      return timer
    end)
    api.nvim_create_autocmd('BufReadPost', { callback = notes('callback') })
    api.nvim_create_autocmd('BufReadPost', { group = api.nvim_create_augroup(name, {}), callback = notes('group') })
  end
end
pep.setup({
  confirm = false,
  specs = {
    {
      { H.src('alpha.nvim'), event = 'BufReadPost *.one', config = slow('alpha') },
      { H.src('gamma'), event = 'BufReadPost *.two', config = slow('gamma') },
      {
        H.src('opy'),
        event = 'User Tree',
        config = function()
          api.nvim_create_autocmd('User', {
            group = api.nvim_create_augroup('tree', {}),
            pattern = 'Tree',
            callback = function()
              vim.g.tree = api.nvim_create_buf(true, true)
              api.nvim_win_set_buf(0, vim.g.tree)
            end,
          })
        end,
      },
    },
  },
})

---@param name string
---@return integer
local function open(name)
  local file = vim.fs.joinpath(H.home, name)
  H.write(file, { name })
  vim.cmd.edit(file)
  return api.nvim_get_current_buf()
end
---@param name string
---@param plugin string
local function load(name, plugin)
  ready[name] = true
  H.wait(function()
    return H.plugin(plugin).state == 'loaded'
  end, plugin)
  vim.wait(50)
end

H.after_startup(function()
  local one = open('a.one')
  local other = open('b.txt')
  load('alpha', 'alpha.nvim')
  H.eq(ran, { { 'callback', true, one }, { 'group', true, one } }, 'both kinds run in the buffer of the event')
  H.eq(api.nvim_get_current_buf(), other, 'and you stay where you are')
  pcall(api.nvim_del_augroup_by_name, 'alpha')
  api.nvim_clear_autocmds({ event = 'BufReadPost' })

  -- Its handlers were cleared with all others: what loads gamma is set again.
  local gamma = H.plugin('gamma')
  require('pep.handler').disarm(gamma)
  require('pep.handler').arm(gamma)
  local two = open('a.two')
  vim.cmd.buffer(other)
  api.nvim_buf_delete(two, { force = true })
  ran = {}
  load('gamma', 'gamma')
  H.eq(ran, {}, 'a file that is gone: nothing to run them for')

  vim.cmd.doautocmd('User Tree')
  H.eq(api.nvim_get_current_buf(), vim.g.tree, 'one that shows another buffer keeps it')
end)
