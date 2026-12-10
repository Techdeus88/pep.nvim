-- Dependencies load first, deepest first; one that cannot load fails its dependent; a
-- cycle in the specs warns and loads both, without hanging.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

pep.setup({
  confirm = false,
  specs = {
    {
      { H.src('alpha.nvim'), cmd = 'AlphaCmd', deps = { 'beta.nvim' } },
      { H.src('beta.nvim'), cmd = 'BetaGo', deps = { 'gamma' } },
      { H.src('gamma'), cmd = 'GammaGo' },
      { H.src('early'), enabled = false },
      { H.src('delta.nvim'), cmd = 'DeltaGo', deps = { 'early' } },
      { H.src('dup-first'), cmd = 'CycA', deps = { 'dup-second' } },
      { H.src('dup-second'), cmd = 'CycB', deps = { 'dup-first' } },
    },
  },
})

H.ready()
local at_registration = {
  cycle = H.noted(
    '^dependency cycle: `dup%-first` → `dup%-second` → `dup%-first`; '
      .. '`dup%-second` loads without waiting for `dup%-first`$'
  ),
  first = H.plugin('dup-first').state,
}

H.after_startup(function()
  H.eq(at_registration, { cycle = true, first = 'pending' }, 'the cycle is reported, whole, before anything loads')
  local alpha, beta, gamma = H.plugin('alpha.nvim'), H.plugin('beta.nvim'), H.plugin('gamma')
  H.eq(pep.load('alpha.nvim'), true, 'load() returns once it has loaded')
  H.eq({ gamma.state, beta.state, alpha.state }, { 'loaded', 'loaded', 'loaded' }, 'with what it needs')
  H.eq(gamma.order < beta.order and beta.order < alpha.order, true, 'deepest first')
  H.eq(gamma.rank < beta.rank and beta.rank < alpha.rank, true, 'as the graph ordered them')
  H.eq(beta.reason, 'dep of alpha.nvim', 'a dependency says whose')

  local delta = H.plugin('delta.nvim')
  H.eq(pep.load('delta.nvim'), false, 'a dependency that cannot load')
  H.eq(delta.state, 'failed', 'fails its dependent')
  H.eq(delta.err, 'dependency `early` is disabled', 'and says why')
  H.eq(vim.api.nvim_get_commands({}).DeltaGo, nil, 'its trigger is gone, so it does not try again')

  H.eq(pep.load('dup-first'), true, 'a cycle in the specs still loads')
  H.eq(H.plugin('dup-second').state, 'loaded', 'both of it')
  H.eq(H.plugin('dup-second').order < H.plugin('dup-first').order, true, 'the cut edge loads first')
  H.eq(#vim.tbl_filter(function(n)
    return n.msg:find('dependency cycle') ~= nil
  end, H.notes), 1, 'warned once, at registration, not again by the loader')
end)
