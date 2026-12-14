-- phases: 2
-- add() while the batch that waited for the UI is cloning: it waits its turn. vim.pack's
-- first call, and the clones pep makes before it, happen once, for the batch.
-- Phase 1, a first start. Phase 2, a new machine with your lockfile: what that lists is
-- cloned once, though two batches would each find it missing.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, disk = require('pep'), require('pep.disk')
local git, clone = require('pep.git'), require('pep.clone')

local names = { 'beta.nvim', 'early', 'cmdy' }
if H.phase == 2 then
  for _, name in ipairs(names) do
    vim.fn.delete(vim.fs.joinpath(disk.dir, name), 'rf')
  end
end
pep.ui_coming = function()
  return true
end

-- beta's clone waits until we say so; every clone is counted.
local go, cloned = false, {}
local run = git.run
---@async
---@diagnostic disable-next-line: duplicate-set-field
git.run = function(args, cwd, opts)
  if args[1] == 'clone' then
    local name = vim.fs.basename(args[#args])
    cloned[name] = (cloned[name] or 0) + 1
    while name == 'beta.nvim' and not go do
      require('pep.async').sleep(10)
    end
  end
  return run(args, cwd, opts)
end
-- And every call of vim.pack.add, with whether pep was cloning.
local calls = {}
local add = vim.pack.add
---@diagnostic disable-next-line: duplicate-set-field
vim.pack.add = function(specs, o)
  calls[#calls + 1] = { #clone.names(), #specs }
  return add(specs, o)
end

pep.setup({ confirm = false, specs = { { { H.src('early'), load = 'now' }, { H.src('beta.nvim'), cmd = 'B' } } } })

H.after_startup(function()
  H.eq(cloned, {}, 'all of it waits for the UI')
  vim.api.nvim_exec_autocmds('UIEnter', {})
  H.wait(function()
    return vim.deep_equal(clone.names(), { 'beta.nvim' })
  end, 'beta to be the one clone left', 10000)
  pep.add({ { H.src('cmdy'), load = 'now' } })
  vim.wait(400)
  H.eq(calls, {}, "vim.pack's first call is the batch's, once it is cloned")
  H.eq(cloned['beta.nvim'], 1, 'and nothing is cloned twice')
  H.eq(H.task(disk.orphans), {}, 'it can tell nothing yet')
  vim.cmd('Pep update beta.nvim')
  H.wait(function()
    return H.noted('plugins are still installing')
  end, 'an update meanwhile to say why not')
  go = true
  H.wait(function()
    return H.plugin('cmdy') ~= nil and H.plugin('cmdy').state == 'loaded'
  end, 'the added one to load', 10000)
  for name, n in pairs(cloned) do
    H.eq(n, 1, name .. ' was cloned once')
  end
  H.eq(calls[1], { 0, 2 }, "the first call has the batch's two")
  H.eq({ H.plugin('early').state, H.plugin('beta.nvim').state }, { 'loaded', 'pending' }, 'the batch is in')
  local lock = vim.json.decode(table.concat(vim.fn.readfile(disk.lockfile()), '\n')).plugins
  local locked = vim.tbl_keys(lock)
  table.sort(locked)
  H.eq(locked, { 'beta.nvim', 'cmdy', 'early' }, 'and the lockfile has them all')
end)
