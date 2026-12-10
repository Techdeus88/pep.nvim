-- With confirm on, a feature that answers Ask decides the install: a no reaches vim.pack's
-- own prompt as a no, and nothing installs; a yes installs without vim.pack asking again.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

local answer, asked = false, {}
events.on('Ask', function(d)
  asked[#asked + 1] = d.names
  d.handled = true
  d.done(answer)
end)
local prompts = 0
---@diagnostic disable-next-line: duplicate-set-field
vim.fn.confirm = function()
  prompts = prompts + 1
  return 1
end

pep.setup({ confirm = true, specs = { { { H.src('beta.nvim'), load = 'now' } } } })
H.ready()
local beta_after = H.plugin('beta.nvim').state

answer = true
pep.add({ { H.src('alpha.nvim'), cmd = 'AlphaCmd' } })

H.after_startup(function()
  H.eq(asked, { { 'beta.nvim' }, { 'alpha.nvim' } }, 'asked about each batch, by name')
  H.eq(beta_after, 'failed', 'a no: not installed')
  H.eq(H.plugin('beta.nvim').failed_in, 'install', 'and marked as an install failure')
  H.eq(H.plugin('alpha.nvim').state, 'pending', 'a yes: installed and armed')
  H.eq(prompts, 0, "vim.pack's own prompt never showed")
  H.eq(H.noted('^nothing installed · 1 plugin failed: beta.nvim'), true, 'a no says nothing installed')
  H.eq(H.noted('^installed 1 plugin: alpha.nvim'), true, 'a yes says what it installed')
end)
