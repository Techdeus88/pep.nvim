-- phases: 5
-- Spec files compiled once and kept: the second session compiles none, an edited file is
-- compiled again, and a cache that is broken, or holds bytecode LuaJIT refuses, is ignored.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')

local file = vim.fs.joinpath(vim.fn.stdpath('cache') --[[@as string]], 'pep', 'specs.mpack')

local function spec(name, value)
  return {
    'return {',
    ('  %q,'):format(H.src(name)),
    "  load = 'now',",
    ('  init = function() vim.g.%s_init = %d end,'):format(name:match('^%w+'), value),
    ('  config = function() vim.g.%s_line = debug.getinfo(1, "Sl") end,'):format(name:match('^%w+')),
    '}',
  }
end
if H.phase == 1 then
  H.write('lua/plugins/alpha.lua', spec('alpha.nvim', 1))
  H.write('lua/plugins/beta.lua', spec('beta.nvim', 1))
  H.write('lua/plugins/gone.lua', { 'return {}' })
  H.write('lua/plugins/wrong.lua', { 'return {', '  oops oops', '}' })
elseif H.phase == 3 then
  H.write('lua/plugins/alpha.lua', spec('alpha.nvim', 2))
  vim.fn.delete(vim.fn.stdpath('config') .. '/lua/plugins/gone.lua')
elseif H.phase == 4 then
  H.write(file, { 'not a cache' })
elseif H.phase == 5 then
  local saved = vim.mpack.decode(vim.fn.readblob(file))
  for _, c in pairs(saved.files) do
    c.code = 'not bytecode'
  end
  local f = assert(io.open(file, 'wb'))
  f:write(vim.mpack.encode(saved))
  f:close()
end

-- The spec files compiled from their text.
local from_text = {}
local real_load = load
---@diagnostic disable-next-line: duplicate-set-field
_G.load = function(chunk, name, mode, ...) -- luacheck: ignore 122
  if mode == 't' and tostring(name):find('lua/plugins/', 1, true) then
    from_text[#from_text + 1] = vim.fs.basename(name)
  end
  return real_load(chunk, name, mode, ...)
end

pep.setup({ confirm = false, specs = 'plugins' })

H.after_startup(function()
  -- One that does not compile is never kept, so it is tried, and reported, every time.
  local expected = ({
    { 'alpha.lua', 'beta.lua', 'gone.lua', 'wrong.lua' },
    { 'wrong.lua' },
    { 'alpha.lua', 'wrong.lua' },
    { 'alpha.lua', 'beta.lua', 'wrong.lua' },
    { 'alpha.lua', 'beta.lua', 'wrong.lua' },
  })[H.phase]
  H.eq(from_text, expected, 'the files compiled')
  H.eq(H.noted('wrong%.lua:2:'), true, 'a syntax error names its line')
  H.eq(vim.g.alpha_init, H.phase < 3 and 1 or 2, 'alpha as its file is now')
  H.eq(vim.g.beta_init, 1, 'beta')
  local at = vim.g.alpha_line
  H.eq(at.source:match('lua/plugins/alpha%.lua$') ~= nil, true, 'a function knows its file')
  H.eq(at.currentline, 5, 'and its line')

  H.wait(function()
    local ok, saved = pcall(function()
      return vim.mpack.decode(vim.fn.readblob(file))
    end)
    local names = {}
    for path, c in pairs(ok and type(saved) == 'table' and saved.files or {}) do
      names[#names + 1] = c.code ~= 'not bytecode' and vim.fs.basename(path) or nil
    end
    table.sort(names)
    return vim.deep_equal(names, H.phase < 3 and { 'alpha.lua', 'beta.lua', 'gone.lua' } or { 'alpha.lua', 'beta.lua' })
  end, 'the compiled files to be saved, without one since deleted')
  H.eq(#vim.fn.glob(file .. '.*', false, true), 0, 'no temporary file is left')
end)
