-- What a load does with opts and config: false turns each off, a wrong type is refused,
-- and the module that gets opts is found by dotted name, as a file beside its folder, and
-- through a symlink.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

-- A local plugin whose setup() counts its calls and keeps its opts in vim.g[name].
---@param name string
---@return string dir
local function plugin(name)
  local dir = vim.fs.joinpath(H.home, 'local', name)
  H.write(dir .. '/lua/' .. name .. '.lua', {
    ('return { setup = function(o) vim.g[%q] = { opts = o } end }'):format(name),
  })
  return dir
end

-- lua/ holds only a symlink to a folder elsewhere.
local linked = vim.fs.joinpath(H.home, 'local', 'linked')
local target = vim.fs.joinpath(H.home, 'local', 'target')
H.write(target .. '/init.lua', { 'return { setup = function(o) vim.g.linked = { opts = o } end }' })
vim.fn.mkdir(linked .. '/lua', 'p')
-- Windows may not let us make one: then the check is skipped.
local has_link = vim.uv.fs_symlink(target, linked .. '/lua/elsewhere', { dir = true }) ~= nil

local specs = {
  { H.src('dotty.ai'), cmd = 'X1', opts = { x = 1 } },
  { H.src('pairy'), cmd = 'X2', opts = { x = 1 } },
  { dir = plugin('optsfalse'), cmd = 'X3', opts = false },
  { dir = plugin('optstrue'), cmd = 'X4', opts = true },
  {
    dir = plugin('fnfalse'),
    cmd = 'X5',
    opts = function()
      return false
    end,
  },
  {
    dir = plugin('fnfill'),
    cmd = 'X6',
    opts = function(_, o)
      o.x = 1
    end,
  },
  { dir = plugin('conffalse'), cmd = 'X7', opts = { x = 1 }, config = false },
  { dir = plugin('conftrue'), cmd = 'X8', opts = false, config = true },
  -- Two specs for one plugin, false and a function in either order.
  {
    dir = plugin('fnthenfalse'),
    cmd = 'X9',
    opts = function(_, o)
      o.x = 1
    end,
  },
  { dir = plugin('fnthenfalse'), opts = false },
  { dir = plugin('falsethenfn'), cmd = 'X10', opts = false },
  {
    dir = plugin('falsethenfn'),
    opts = function(_, o)
      o.x = 1
    end,
  },
}
if has_link then
  specs[#specs + 1] = { dir = linked, cmd = 'X11', opts = { x = 1 } }
end
pep.setup({ confirm = false, specs = { specs } })

H.after_startup(function()
  H.eq(pep.load('dotty.ai'), true, 'a dotted name loads')
  H.eq(H.plugin('dotty.ai').main_used, 'dotty.ai', 'as the module at that path')
  H.eq(vim.g.dotty_opts, { x = 1 }, 'which gets opts')
  H.eq(pep.load('pairy'), true, 'a file beside its folder is one module')
  H.eq(vim.g.pairy_opts, { x = 1 }, 'which gets opts')
  if has_link then
    H.eq(pep.load('linked'), true, 'a symlinked module is found')
    H.eq(vim.g.linked, { opts = { x = 1 } }, 'and gets opts')
  end

  H.eq(pep.load('optsfalse'), true, 'opts = false loads')
  H.eq(vim.g.optsfalse, nil, 'without calling setup()')
  H.eq(pep.load('optstrue'), false, 'opts = true is refused')
  H.eq(vim.g.optstrue, nil, 'before setup() sees it')
  H.eq(H.noted('optstrue.*opts: must be a table, a function or false, got boolean'), true, 'and says why')
  H.eq(pep.load('fnfalse'), false, 'an opts function returning false is refused')
  H.eq(H.noted('fnfalse.*must return a table or nil'), true, 'and says why')
  H.eq(pep.load('fnfill'), true, 'an opts function may fill in its argument')
  H.eq(vim.g.fnfill, { opts = { x = 1 } }, 'and setup() gets that')

  H.eq(pep.load('conffalse'), true, 'config = false loads')
  H.eq(vim.g.conffalse, nil, 'without calling setup(), though it has opts')
  H.eq(pep.load('conftrue'), true, 'config = true loads')
  H.eq(vim.g.conftrue ~= nil, true, 'and calls setup() without opts')

  H.eq(pep.load('fnthenfalse'), true, 'false after a function loads')
  H.eq(vim.g.fnthenfalse, nil, 'and drops its opts')
  H.eq(pep.load('falsethenfn'), true, 'a function after false loads')
  H.eq(vim.g.falsethenfn, { opts = { x = 1 } }, 'and its opts count')
end)
