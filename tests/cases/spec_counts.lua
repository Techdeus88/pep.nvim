-- With debug on, the log says how many specs and dependencies each spec file gave, and all
-- of them. Each plugin counts once, so the files add up to the plugins registered.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, log, state = require('pep'), require('pep.log'), require('pep.state')

--- A local plugin as a spec, written out for a spec file.
---@param name string
---@param rest? string
---@return string
local function plugin(name, rest)
  local dir = vim.fs.joinpath(H.home, 'local', name)
  vim.fn.mkdir(dir, 'p')
  return ('{ dir = %q%s }'):format(dir, rest or '')
end

-- `b` has a spec in two.lua; `shared` is named by both files and by `inner`.
local inner = plugin('inner', ', deps = { ' .. plugin('shared') .. ' }')
H.write('lua/plugins/one.lua', {
  'return {',
  plugin('a', ', deps = { ' .. inner .. ', ' .. plugin('b') .. ', "c" }') .. ',',
  plugin('c') .. ',',
  '}',
})
-- The second spec of `b` is the same plugin.
H.write('lua/plugins/two.lua', {
  'return {',
  plugin('b', ', deps = { ' .. plugin('shared') .. ', ' .. plugin('last') .. ' }') .. ',',
  plugin('b', ', lazy = true') .. ',',
  '}',
})
H.write('lua/plugins/zero.lua', { 'return {}' })

pep.setup({
  confirm = false,
  debug = true,
  disable_runtime = {},
  specs = { import = 'plugins', { { dir = vim.fs.joinpath(H.home, 'local', 'a'), lazy = true } } },
})

H.after_startup(function()
  local text = ''
  H.wait(function()
    local f = io.open(log.path)
    text = f and f:read('*a') or ''
    if f then
      f:close()
    end
    return text:find('[setup] Done', 1, true) ~= nil
  end, 'the log')
  for _, want in ipairs({
    'one.lua: 2 specs, 2 dependencies',
    'two.lua: 2 specs, 1 dependencies',
    'zero.lua: 0 specs, 0 dependencies',
    'collect: 5 specs, 3 dependencies: 6 plugins',
    'register: 5 specs, 3 dependencies: 6 plugins',
    'register: 6 added, 0 respecced',
  }) do
    H.eq(text:find(want, 1, true) ~= nil, true, want)
  end
  H.eq(text:find('inline specs from [^\n]*: 1 specs, 0 dependencies') ~= nil, true, 'inline specs count too')
  H.eq(#state.list, 6, 'as many plugins as registered')
end)
