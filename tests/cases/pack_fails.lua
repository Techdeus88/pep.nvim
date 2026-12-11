-- vim.pack fails on what pep cloned, and deletes it: something called vim.pack.get() before
-- pep's first call, so vim.pack knows of no installed plugin and clones over each one. pep
-- says they failed, runs no build in a folder that is gone, and install() brings them back.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events, disk = require('pep'), require('pep.events'), require('pep.disk')

-- Headless Neovim never gets a UI; pretend one is coming, and send UIEnter by hand.
pep.ui_coming = function()
  return true
end

local installed ---@type { names: string[], failed: string[] }?
events.on('Installed', function(d)
  installed = d
end)
local builds = {}
events.on('Build', function(d)
  builds[#builds + 1] = { name = d.plugin.name, ok = d.ok }
end)

pep.setup({
  confirm = false,
  specs = { { { H.src('early'), load = 'now' }, { H.src('beta.nvim'), build = 'touch built' } } },
})

---@param name string
---@return boolean
local function on_disk(name)
  return vim.uv.fs_stat(vim.fs.joinpath(disk.dir, name)) ~= nil
end

H.after_startup(function()
  vim.pack.get(nil, { info = false })
  vim.api.nvim_exec_autocmds('UIEnter', {})
  H.wait(function()
    return installed ~= nil
  end, 'the batch to end')
  -- Time for a build to start, if one wrongly does.
  vim.wait(200)

  local failed = installed and installed.failed or {}
  table.sort(failed)
  H.eq(failed, { 'beta.nvim', 'early' }, 'Installed names both as failed')
  H.eq(H.noted('^installed %d'), false, 'nothing says they installed')
  H.eq(H.noted('not installed: .*already exists'), true, "and vim.pack's reason is reported")
  for _, name in ipairs({ 'early', 'beta.nvim' }) do
    local p = H.plugin(name)
    H.eq({ p.state, p.failed_in, p.path }, { 'failed', 'install' }, name .. ' failed to install')
    H.eq(on_disk(name), false, name .. ' left no folder, which the next start would take as installed')
  end
  H.eq(builds, {}, 'no build ran')

  pep.install()
  H.ready()
  H.eq(H.plugin('early').state, 'loaded', 'install() tries again, and it loads')
  H.wait(function()
    return #builds > 0
  end, 'the build')
  H.eq(builds, { { name = 'beta.nvim', ok = true } }, 'and the build runs')
  H.eq(on_disk('beta.nvim/built'), true, 'in the plugin')
end)
