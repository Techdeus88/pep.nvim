-- pep.base_stats(), which needs no add-on: the startup time, from your start_time or, with none, from when the OS
-- started Neovim; it reads live until the first UIEnter or VimEnter, then stays put.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local clock = require('pep.clock')

-- The OS answers on every system this runs on, and before setup() too.
local ms, source = clock.since_start()
H.eq(source, 'os', 'the OS says when Neovim started')
H.eq(ms > 0 and ms < 60e3, true, 'a few ms to seconds ago: ' .. ms)
local _, fallback = clock.since_start('Plan9')
H.eq(fallback, 'cpu', 'elsewhere, CPU time')

pep.setup({ confirm = false, specs = {} })
local live = pep.base_stats()
H.eq(live.source, 'os', 'no start_time: counted from the OS start')
H.eq(type(live.startup_ms), 'number', 'it answers before the UI is up')
-- The process started before init.lua ran, so the OS start is no later than now minus that.
H.eq(pep.start_time() <= vim.uv.hrtime() - live.startup_ms * 1e6 + 1e6, true, 'start_time agrees with base_stats()')

H.after_startup(function()
  H.eq(live.count, 0, 'no plugins')
  H.eq(pep.stats, nil, 'stats() comes from the add-on')
  local frozen = pep.base_stats().startup_ms
  H.eq(frozen >= live.startup_ms, true, 'frozen at VimEnter, after setup()')
  vim.uv.sleep(20)
  H.eq(pep.base_stats().startup_ms, frozen, 'and stays put')

  -- A start_time from your init.lua wins; one from another clock is ignored.
  pep.opts.start_time = vim.uv.hrtime() - 5e6
  local s, from = pep.start_time()
  H.eq(from, 'init', 'start_time is used')
  H.eq(s, pep.opts.start_time, 'as given')
  pep.opts.start_time = os.time()
  H.eq(select(2, pep.start_time()), 'os', 'an os.time() is not an hrtime: the OS start is used')
  pep.opts.start_time = nil
end)
