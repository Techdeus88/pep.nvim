-- phases: 5
-- A spec file that fails to load names no plugins, so those look like strays on disk. While
-- there is one, a clean deletes nothing, with ! and as part of a sync too.
-- Phase 1 installs all; then a file with a syntax error, one whose spec lost its src, and
-- specs that fail as a whole; phase 5, all read again, is a clean that does delete.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, disk = require('pep'), require('pep.disk')

local beta = ('return { { %q, cmd = "BetaGo" } }'):format(H.src('beta.nvim'))
H.write('lua/plugins/alpha.lua', { ('return { { %q, cmd = "AlphaCmd" } }'):format(H.src('alpha.nvim')) })
H.write(
  'lua/plugins/beta.lua',
  { ({
    beta,
    'return { { "',
    'return { { cmd = "BetaGo" } }',
    beta,
    'return {}',
  })[H.phase] }
)
-- A root that is none stops setup() from reading the rest.
pep.setup({ confirm = false, specs = { import = 'plugins', H.phase == 4 and 42 or nil } })

H.after_startup(function()
  local beta_dir = vim.fs.joinpath(disk.dir, 'beta.nvim')
  local function names()
    return vim.tbl_map(function(o) ---@param o pep.Orphan
      return o.name
    end, H.task(disk.orphans))
  end
  if H.phase == 1 then
    H.eq(names(), {}, 'no strays')
    return
  elseif H.phase == 5 then
    H.eq(names(), { 'beta.nvim', 'cmdy' }, 'every file is fine, and names these no more: strays')
    vim.cmd('Pep! clean')
    H.wait(function()
      return not vim.uv.fs_stat(beta_dir)
    end, 'the clean')
    return
  end
  if H.phase == 4 then
    -- Nothing registered, so nothing went to vim.pack either: have it know what is on disk.
    pep.add({ { H.src('cmdy'), cmd = 'CmdyBuild' } })
    H.ready()
  end
  H.eq(names(), {}, 'a stray or not, nobody can tell')
  for _, cmd in ipairs({ 'Pep! clean', 'Pep! sync', 'Pep clean' }) do
    H.notes = {}
    vim.cmd(cmd)
    H.wait(function()
      return H.noted('^clean: nothing deleted')
    end, cmd .. ' to say why not')
    H.eq(H.noted(H.phase == 4 and 'setup%(%)' or 'plugins/beta%.lua'), true, 'and what is broken')
  end
  vim.wait(200)
  H.eq(vim.uv.fs_stat(beta_dir) ~= nil, true, 'beta is still there')
  H.eq(vim.uv.fs_stat(vim.fs.joinpath(disk.dir, 'alpha.nvim')) ~= nil, true, 'and alpha')
  if H.phase == 2 then
    -- Mended, and read again.
    H.write('lua/plugins/beta.lua', { 'return {}' })
    pep.add({ import = 'plugins' })
    H.ready()
    H.eq(names(), { 'beta.nvim' }, 'once it loads, pep can tell')
  end
end)
