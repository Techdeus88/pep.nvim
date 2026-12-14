-- phases: 2
-- add() while vim.pack installs the batch that waited for the UI: it waits its turn, and
-- vim.pack's first call is the batch's alone.
-- Phase 1, a first start. Phase 2, a new machine with your lockfile: what that lists is
-- cloned once, though two batches would each find it missing.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, disk = require('pep'), require('pep.disk')

if H.phase == 2 then
  for _, name in ipairs({ 'beta.nvim', 'early', 'cmdy' }) do
    vim.fn.delete(vim.fs.joinpath(disk.dir, name), 'rf')
  end
end
pep.ui_coming = function()
  return true
end

-- beta's clone takes a second, with an add() and an update asked for meanwhile; every
-- clone is counted.
local cloned, orphans = {}, nil
local system = vim.system
---@diagnostic disable-next-line: duplicate-set-field
vim.system = function(cmd, ...)
  if vim.list_contains(cmd, 'clone') then
    local name = vim.fs.basename(cmd[#cmd])
    cloned[name] = (cloned[name] or 0) + 1
    if name == 'beta.nvim' then
      cmd = vim.list_extend({ 'sh', '-c', 'sleep 1; exec "$@"', 'sh' }, cmd)
      vim.schedule(function()
        pep.add({ { H.src('cmdy'), load = 'now' } })
        vim.cmd('Pep update beta.nvim')
        require('pep.async').spawn(
          'orphans',
          ---@async
          function()
            orphans = disk.orphans()
          end
        )
      end)
    end
  end
  return system(cmd, ...)
end
-- And every call of vim.pack.add: how many specs, and whether another one was running.
local calls, running = {}, 0
local add = vim.pack.add
---@diagnostic disable-next-line: duplicate-set-field
vim.pack.add = function(specs, o)
  calls[#calls + 1] = { specs = #specs, running = running }
  running = running + 1
  local r = vim.F.pack_len(pcall(add, specs, o))
  running = running - 1
  assert(r[1], r[2])
end

pep.setup({ confirm = false, specs = { { { H.src('early'), load = 'now' }, { H.src('beta.nvim'), cmd = 'B' } } } })

H.after_startup(function()
  H.eq(cloned, {}, 'all of it waits for the UI')
  vim.api.nvim_exec_autocmds('UIEnter', {})
  H.wait(function()
    return H.plugin('cmdy') ~= nil and H.plugin('cmdy').state == 'loaded'
  end, 'the added one to load', 10000)
  H.eq(cloned, { ['beta.nvim'] = 1, early = 1, cmdy = 1 }, 'each is cloned once')
  H.eq(calls[1], { specs = 2, running = 0 }, "the first call is the batch's")
  H.eq(calls[2], { specs = 1, running = 0 }, 'then comes the added one')
  H.eq(H.noted('plugins are still installing'), true, 'an update meanwhile says why not')
  H.eq(orphans, {}, 'and nothing looks like a stray')
  H.eq({ H.plugin('early').state, H.plugin('beta.nvim').state }, { 'loaded', 'pending' }, 'the batch is in')
  local lock = vim.json.decode(table.concat(vim.fn.readfile(disk.lockfile()), '\n')).plugins
  local locked = vim.tbl_keys(lock)
  table.sort(locked)
  H.eq(locked, { 'beta.nvim', 'cmdy', 'early' }, 'and the lockfile has them all')
end)
