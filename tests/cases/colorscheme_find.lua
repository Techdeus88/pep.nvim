-- phases: 5
-- Which plugin has your colorscheme: the one with a file of that name, whatever it is called;
-- before that is on disk, the likely one by its name or its owner's. One of Neovim's own
-- needs none. Phases 2 to 5: one nobody has, an installed plugin that is off, and one
-- installed under a name that gives nothing away.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, theme = require('pep'), require('pep.theme')

local pack = vim.fs.joinpath(H.home, 'local', 'grabbag')
H.write(pack .. '/colors/miniautumn.lua', { "vim.g.colors_name = 'miniautumn'" })

local asked = ({ 'habamax', 'nosuch', 'colory', 'colory', 'miniautumn' })[H.phase]
pep.setup({
  confirm = false,
  colorscheme = asked,
  specs = {
    {
      { H.src('alpha.nvim'), load = 'now' },
      { H.src('colory'), cmd = 'Colory', cond = H.phase ~= 3, enabled = H.phase ~= 4 },
      { name = 'grabbag', src = 'x/grabbag', dir = pack, event = 'User Never' },
    },
  },
})
local at_return = vim.g.colors_name

H.after_startup(function()
  if H.phase == 1 then
    H.eq(at_return, 'habamax', "Neovim's own")
    H.eq(H.plugin('colory').state, 'pending', 'and no plugin is loaded for it')

    -- The likely one, by name alone.
    local state = require('pep.state')
    ---@param name string
    ---@param srcs string[]
    ---@return string?
    local function likely(name, srcs)
      package.loaded['pep.theme'] = nil
      local fresh = require('pep.theme')
      fresh.start(name)
      local list, plugins = state.list, state.plugins
      state.list, state.plugins = {}, {}
      for _, src in ipairs(srcs) do
        ---@diagnostic disable-next-line: missing-fields
        state.add({ name = src:match('[^/]+$'), src = 'https://github.com/' .. src, deps = {} } --[[@as pep.Plugin]])
      end
      local group = fresh.group()
      state.list, state.plugins = list, plugins
      return group[1] and group[1].name
    end
    H.eq(likely('oxocarbon', { 'a/lualine.nvim', 'nyoom/oxocarbon.nvim' }), 'oxocarbon.nvim')
    H.eq(likely('tokyonight-moon', { 'folke/flash.nvim', 'folke/tokyonight.nvim' }), 'tokyonight.nvim')
    H.eq(likely('rose-pine-moon', { 'a/pine', 'rose-pine/neovim' }), 'neovim', "its owner's name")
    H.eq(likely('miniautumn', { 'nvim-mini/mini.icons', 'nvim-mini/mini.nvim' }), 'mini.nvim', 'its own name first')
    H.eq(likely('material-oceanic', { 'a/mat.nvim', 'a/material.nvim' }), 'material.nvim', 'the longest')
    H.eq(likely('oxocarbon', { 'a/lualine.nvim', 'a/ox' }), nil, 'none, rather than any')
    H.eq(likely('habamax', { 'a/habamax.nvim' }), nil, 'Neovim has it, so it can wait')
  elseif H.phase == 2 then
    H.eq(H.noted('colorscheme `nosuch`: none of your plugins has it'), true, 'says so')
    H.eq(H.plugin('alpha.nvim').state, 'loaded', 'and the rest goes on')
    pep.add({ { H.src('modly'), load = 'now' } })
    H.ready()
    H.eq(#vim.tbl_filter(function(n)
      return n.msg:find('nosuch') ~= nil
    end, H.notes), 1, 'once')
  elseif H.phase == 3 then
    H.eq(at_return, nil)
    H.eq(H.noted('colorscheme `colory` is not set: its plugin `colory` is off'), true, 'says so')
    pep.enable('colory')
    H.ready()
    H.eq({ vim.g.colors_name, H.plugin('colory').state }, { 'colory', 'loaded' }, 'turned on, it is applied')
  elseif H.phase == 4 then
    H.eq(H.noted('its plugin `colory` is off'), true, 'off for good')
    H.eq(H.plugin('colory').state, 'disabled')
  else
    H.eq(at_return, 'miniautumn', 'found by its file')
    H.eq(theme.plugin and theme.plugin.name, 'grabbag')
    H.eq(H.plugin('grabbag').state, 'loaded', 'though its spec waits for an event')
  end
end)
