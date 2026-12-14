-- A `keys` entry that names no key is reported, with what it was, and skipped; the good
-- ones around it still arm. Options beside the list, not in a key, are reported too.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')

require('pep').setup({
  confirm = false,
  specs = {
    { H.src('oncy'), keys = { '<leader>o', 42, { mode = 'x' }, '', { '<leader>p', mode = 'n' }, desc = 'mine' } },
  },
})

H.after_startup(function()
  local p = H.plugin('oncy')
  local lhs = vim.tbl_map(function(k)
    return k.lhs
  end, p.triggers.keys)
  H.eq(lhs, { '<leader>o', '<leader>p' }, 'the good keys arm')
  H.eq(H.noted('`oncy` `keys` takes an lhs .-got 42: skipped'), true, 'a number')
  H.eq(H.noted('got { mode = "x" }: skipped'), true, 'a table without its lhs')
  H.eq(H.noted('got "": skipped'), true, 'an empty lhs')
  H.eq(H.noted('desc beside them is ignored'), true, 'options beside the list')
  H.eq(vim.fn.maparg('<leader>p', 'n') ~= '', true, 'a stub is mapped')
end)
