-- A plugin a FileType event loads may bring ftdetect scripts: buffers opened before it
-- loaded get their filetype then. Only the folders of the plugins that just loaded are
-- looked in.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')

vim.filetype.add({ extension = { cnc = 'cnc' } })
require('pep').setup({ confirm = false, specs = { { H.src('detecty'), ft = 'cnc' } } })

H.after_startup(function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  vim.cmd.edit(dir .. '/a.dty')
  local dty = vim.api.nvim_get_current_buf()
  H.eq(vim.bo[dty].filetype, '', 'no filetype before the plugin loads')

  vim.cmd.edit(dir .. '/b.cnc')
  H.wait(function()
    return H.plugin('detecty').state == 'loaded'
  end, 'the FileType trigger to load it')
  H.eq(vim.bo[dty].filetype, 'detecty', 'the earlier buffer got the filetype the plugin brings')
end)
