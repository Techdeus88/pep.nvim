-- load = 'later_if_args': later with a file on the command line, so it opens first, and
-- now without one. `replay` goes with it, since it may load after the file's events.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

local child = vim.env.PEP_LATER_IF_ARGS
pep.setup({
  confirm = false,
  specs = { { { H.src('alpha.nvim'), load = 'later_if_args', replay = true } } },
})
H.ready()
local at_setup = H.plugin('alpha.nvim').when

H.after_startup(function()
  H.eq(H.noted('replay'), false, '`replay` is fine on it')
  H.wait(function()
    return H.plugin('alpha.nvim').state == 'loaded'
  end, 'it to load')
  H.eq({ at_setup, H.plugin('alpha.nvim').reason }, child and { 'later', 'later' } or { 'now', 'now' }, 'its moment')
  if child then
    return
  end
  -- Again, with a file.
  local file = vim.fs.joinpath(H.home, 'file.txt')
  vim.fn.writefile({ 'text' }, file)
  local r = vim
    .system({ vim.v.progpath, '--headless', '-u', vim.env.PEP_ROOT .. '/tests/cases/later_if_args.lua', file }, {
      env = { PEP_LATER_IF_ARGS = '1' },
      text = true,
    })
    :wait(20000)
  H.eq(r.code, 0, 'with a file argument: ' .. r.stderr)
end)
