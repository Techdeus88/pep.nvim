-- phases: 3
-- The live first start.
-- Phase 1, a first start: nothing on disk, a UI is coming, so everything waits for
-- UIEnter; add() calls meanwhile join the batch; Installing and Installed frame it.
-- Phase 2, a spec whose src does not exist: what is on disk starts as usual during
-- init.lua, and only the missing plugin waits for the UI.
-- Phase 3, a new machine with your lockfile: a locked plugin is gone from disk, so
-- the whole batch waits, since vim.pack's first call would install it anyway.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, events, pack = require('pep'), require('pep.events'), require('pep.disk')

if H.phase == 3 then
  vim.fn.delete(vim.fs.joinpath(pack.dir, 'beta.nvim'), 'rf')
end

-- Headless Neovim never gets a UI; pretend one is coming, and send UIEnter by hand.
pep.ui_coming = function()
  return true
end

local seen = { done = {} }
-- What had loaded when User pepDone fired.
vim.api.nvim_create_autocmd('User', {
  pattern = 'pepDone',
  callback = function()
    seen.done[#seen.done + 1] = { early = H.plugin('early').state, installed = seen.failed ~= nil }
  end,
})
events.on('Installing', function(d)
  seen.installing = d.names
end)
events.on('Installed', function(d)
  seen.failed = d.failed
end)

-- Called before setup(), as in the README: it waits with the batch too.
pep.now(function()
  vim.g.early_now_saw = H.plugin('early').state
end)
pep.later(function()
  seen.later = H.plugin('early').state
end)
events.on('Later', function()
  seen.later_event = H.plugin('beta.nvim').state
end)

pep.setup({
  confirm = false,
  specs = { { { H.src('early'), load = 'now' }, { H.src('beta.nvim') }, { H.src('missing') } } },
})
pep.add({ { H.src('alpha.nvim'), cmd = 'AlphaCmd' } })
-- A :Cmd build needs its plugin loaded, so it must wait until the batch is armed.
pep.add({ { H.src('cmdy'), cmd = 'CmdyGo', build = ':CmdyBuild' } })
-- While the batch waits, pep.now() waits with it.
pep.now(function()
  vim.g.now_saw = H.plugin('early').state
end)
H.ready()
local after_setup = { early = H.plugin('early').state, alpha = H.plugin('alpha.nvim').state, now_ran = vim.g.now_saw }
local early_now_ran = vim.g.early_now_saw

--- later() and the Later event waited for the batch.
local function later_after_batch()
  H.wait(function()
    return seen.later_event ~= nil
  end, 'the later queue')
  H.eq({ seen.later, seen.later_event }, { 'loaded', 'loaded' }, 'later() and Later come after the batch')
end

--- User pepDone fired once, after the batch installed and its now plugins loaded.
local function done_after_batch()
  H.wait(function()
    return #seen.done > 0
  end, 'User pepDone')
  H.eq(seen.done, { { early = 'loaded', installed = true } }, 'pepDone once the batch has installed and loaded')
end

local function ui_enter()
  H.eq(seen.done, {}, 'no pepDone while a batch waits for the UI')
  H.eq(early_now_ran, nil, 'now() called before setup() waits too')
  H.eq({ seen.later, seen.later_event }, {}, 'and so do later() and Later')
  vim.api.nvim_exec_autocmds('UIEnter', {})
  H.wait(function()
    return seen.failed ~= nil and H.plugin('beta.nvim').state == 'loaded'
  end, 'the batch to install and start')
  table.sort(seen.installing)
end

H.after_startup(function()
  if H.phase == 2 then
    H.eq(after_setup.early, 'loaded', 'what is on disk loads during init.lua as usual')
    H.eq(H.plugin('missing').state, 'registered', 'only the missing plugin waits')
    H.eq(after_setup.now_ran, 'loaded', 'and now() runs during init.lua as usual')
    H.eq(early_now_ran, 'loaded', 'called before setup() or after')
    H.eq(seen.done, {}, 'pepDone waits for the missing plugin too')
    vim.api.nvim_exec_autocmds('UIEnter', {})
    H.wait(function()
      return seen.failed ~= nil
    end, 'the missing plugin to be tried')
    H.eq(seen.installing, { 'missing' }, 'and is the only one installed on UIEnter')
    done_after_batch()
    return
  elseif H.phase == 3 then
    H.eq(after_setup.early, 'registered', 'a locked plugin is missing: everything waits')
    H.eq(after_setup.now_ran, nil, 'now() too')
    ui_enter()
    H.eq(seen.installing, { 'beta.nvim', 'missing' }, 'the locked plugin is installed again')
    done_after_batch()
    later_after_batch()
    return
  end

  H.eq(after_setup, { early = 'registered', alpha = 'registered' }, 'setup waits for the UI, and so does now()')
  H.eq(vim.uv.fs_stat(pack.dir .. '/early'), nil, 'nothing installed before UIEnter')
  H.eq(pack.idle(), false, 'and vim.pack not called yet')
  ui_enter()
  H.eq(
    seen.installing,
    { 'alpha.nvim', 'beta.nvim', 'cmdy', 'early', 'missing' },
    'one batch, the add() calls joined it'
  )
  H.eq(seen.failed, { 'missing' }, 'Installed names what did not install')
  done_after_batch()
  H.eq(H.plugin('early').reason, 'now', 'now plugins load right after the batch')
  H.eq(vim.g.early_did_enter, 1, 'after VimEnter on a first start')
  vim.cmd('AlphaCmd go')
  H.eq(vim.g.alpha_cmd.args, 'go', 'triggers are armed after the batch')
  H.eq(H.plugin('missing').failed_in, 'install', 'a failed install is marked')
  H.eq(vim.g.cmdy_built, true, 'a :Cmd build ran once its plugin was armed')
  H.eq(vim.g.now_saw, 'loaded', 'now() ran after the batch, once its now plugins loaded')
  H.eq(vim.g.early_now_saw, 'loaded', 'and so did the one called before setup()')
  later_after_batch()
  H.eq(H.plugin('cmdy').state, 'pending', 'its plugin/ files were enough: it still waits for its trigger')
end)
