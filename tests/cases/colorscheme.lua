-- phases: 4
-- setup()'s `colorscheme`: its plugin comes before all others, and is applied before they load.
-- Phase 1, a first start: it installs first, and is applied while the rest of the batch
-- still installs.
-- Phase 2, the next start: applied when setup() returns, whatever its spec says.
-- Phase 3, a locked plugin is gone, so the whole batch waits for the UI; your colors do not.
-- Phase 4, it has a build to run on install: it waits for that, and still comes first.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events, disk = require('pep'), require('pep.events'), require('pep.disk')

if H.phase == 3 then
  vim.fn.delete(vim.fs.joinpath(disk.dir, 'beta.nvim'), 'rf')
elseif H.phase == 4 then
  vim.fn.delete(disk.dir, 'rf')
  vim.fn.delete(disk.lockfile())
end
if H.phase ~= 2 then
  pep.ui_coming = function()
    return true
  end
end
-- One at a time, so the order shows.
require('pep.clone').parallel = 1

local loaded, installed, set = {}, {}, {}
events.on('Load', function(d)
  loaded[#loaded + 1] = d.plugin.name
end)
events.on('Progress', function(d)
  if d.name and d.title:find('^Installing') and not vim.list_contains(installed, d.name) then
    installed[#installed + 1] = d.name
  end
end)
local batch_done = false
events.on('Installed', function()
  batch_done = true
end)
vim.api.nvim_create_autocmd('ColorScheme', {
  callback = function(ev)
    set[#set + 1] = { ev.match, loaded = #loaded, installed = #installed, batch_done = batch_done }
  end,
})

pep.setup({
  confirm = false,
  colorscheme = 'colory',
  specs = {
    {
      {
        H.src('alpha.nvim'),
        load = 'now',
        config = function()
          vim.g.alpha_saw = vim.g.colors_name or 'none'
        end,
      },
      { H.src('beta.nvim'), load = 'now' },
      -- Its spec says otherwise, and it needs another.
      {
        H.src('colory'),
        cmd = 'Colory',
        deps = { H.src('modly') },
        build = H.phase == 4 and function()
          vim.g.built = #loaded
        end or nil,
      },
    },
  },
})
H.ready()
local at_return = { vim.g.colors_name, H.plugin('colory').state, H.plugin('alpha.nvim').state }

H.after_startup(function()
  if H.phase == 2 then
    H.eq(at_return, { 'colory', 'loaded', 'loaded' }, 'applied when setup() returns')
    H.eq(loaded, { 'modly', 'colory', 'alpha.nvim', 'beta.nvim' }, 'what it needs, then itself, then the rest')
  elseif H.phase == 3 then
    H.eq(at_return, { 'colory', 'loaded', 'registered' }, 'the rest waits, your colors do not')
    H.eq(#H.task(disk.locked_missing), 1, 'for a plugin the lockfile lists')
  else
    H.eq(at_return, { nil, 'registered', 'registered' }, 'nothing on disk: all of it waits')
  end
  if H.phase ~= 2 then
    vim.api.nvim_exec_autocmds('UIEnter', {})
    H.wait(function()
      return H.plugin('beta.nvim').state == 'loaded' and H.plugin('alpha.nvim').state == 'loaded'
    end, 'the batch', 10000)
  end

  H.eq(#set, 1, 'applied once')
  H.eq(set[1][1], 'colory')
  H.eq(vim.g.alpha_saw, 'colory', 'a plugin that reads colors as it loads finds them')
  H.eq(vim.list_slice(loaded, 1, 2), { 'modly', 'colory' }, 'loaded first')
  H.eq(H.plugin('colory').rank, 2, 'and first in the order, after what it needs')
  if H.phase == 1 then
    local two = vim.list_slice(installed, 1, 2)
    table.sort(two)
    H.eq(two, { 'colory', 'modly' }, 'installed first, both of them')
    H.eq({ set[1].installed < 4, set[1].batch_done }, { true, false }, 'applied while the others install')
  elseif H.phase == 4 then
    H.eq(vim.g.built, 0, 'its build ran before anything loaded')
    H.eq(set[1].batch_done, true, 'after the batch')
  end
  H.eq(H.noted('colorscheme'), false, 'nothing to report')
end)
