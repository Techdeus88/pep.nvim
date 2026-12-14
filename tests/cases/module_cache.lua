-- phases: 4
-- The map of which plugin has which module, kept between sessions: saved by the first,
-- used by the second, and read again once a lua/ folder has changed or the file is broken.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local cache = require('pep.cache')

local file = vim.fs.joinpath(vim.fn.stdpath('cache') --[[@as string]], 'pep', 'modules.mpack')
local mine = vim.fs.joinpath(H.home, 'mine')

H.write(mine .. '/lua/mine_one.lua', { 'return 1' })
if H.phase == 3 then
  -- A module of a local plugin, which no lockfile knows of.
  H.write(mine .. '/lua/mine_two.lua', { 'return 2' })
elseif H.phase == 4 then
  H.write(file, { 'not a cache' })
end

local hits, misses, saved_early = 0, 0, false
local read = cache.read
---@diagnostic disable-next-line: duplicate-set-field
cache.read = function(key)
  local tops = read(key)
  hits, misses = hits + (tops and 1 or 0), misses + (tops and 0 or 1)
  return tops
end

pep.setup({
  confirm = false,
  specs = {
    {
      { H.src('modly'), cmd = 'ModlyGo' },
      -- Two with one module: the first declared has it, from the cache too.
      { H.src('dup-first'), cmd = 'DupOne' },
      { H.src('dup-second'), cmd = 'DupTwo' },
      { dir = mine, cmd = 'MineGo' },
    },
  },
})
local got = { require('modly').name, require('dupmod').from, require('mine_one') }
saved_early = H.phase == 1 and vim.uv.fs_stat(file) ~= nil

H.after_startup(function()
  H.eq(got, { 'modly', 'first', 1 }, 'require() finds each module')
  H.eq(saved_early, false, 'nothing is written during startup')
  if H.phase == 2 then
    H.eq({ hits > 0, misses }, { true, 0 }, 'the second session reads no lua/ folder')
  else
    H.eq({ hits, misses > 0 }, { 0, true }, 'the map is read from the lua/ folders')
  end
  if H.phase >= 3 then
    vim.cmd('silent! MineGo')
    H.eq(H.plugin('mine').state, 'loaded', 'the local plugin')
    H.eq(require('mine_two'), 2, 'its new module')
  end
  -- What is saved is what the next session looks up.
  H.wait(function()
    return read(cache.key(require('pep.state').list, require('pep.disk').path_of)) ~= nil
  end, 'the map to be saved')
end)
