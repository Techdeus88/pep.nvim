-- :Pep runs each subcommand as a task: the command returns at once, the work reports.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

local src, dir = H.own('gamma')
pep.setup({
  confirm = false,
  specs = {
    {
      { src, name = 'gamma', cmd = 'GammaGo', build = 'echo built' },
      { H.src('alpha.nvim'), cmd = 'AlphaCmd' },
    },
  },
})

H.after_startup(function()
  H.eq(vim.fn.getcompletion('Pep up', 'cmdline'), { 'update' }, 'completes subcommands')
  H.eq(vim.fn.getcompletion('Pep load al', 'cmdline'), { 'alpha.nvim' }, 'and plugin names')

  vim.cmd('Pep load alpha.nvim')
  H.wait(function()
    return H.plugin('alpha.nvim').state == 'loaded'
  end, ':Pep load')

  local gamma = H.plugin('gamma')
  H.wait(function()
    return gamma.activity == nil
  end, 'the first build')
  gamma.build_log = nil
  vim.cmd('Pep build gamma')
  H.wait(function()
    return gamma.build_log and gamma.build_log[1] == 'built'
  end, ':Pep build')

  H.commit(dir, 'new')
  local t = vim.uv.hrtime()
  vim.cmd('Pep! update gamma')
  H.eq((vim.uv.hrtime() - t) / 1e6 < 200, true, ':Pep update returns at once')
  H.wait(function()
    return H.noted('updated 1 plugin: gamma')
  end, 'the update to report')

  vim.cmd('Pep')
  H.eq(H.noted('1 loaded · 1 pending'), true, ':Pep says how many are in each state')
  H.wait(function()
    return H.noted('^2 plugins on disk · 2 added this session · in')
  end, ':Pep to say what vim.pack has')
  vim.cmd('Pep nope')
  H.eq(H.noted('no subcommand `nope`'), true, 'and what it cannot do')
end)
