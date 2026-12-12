-- The messages add-on: all vim.pack says is caught as it says it, and shown or kept as
-- decide() says. With it off, vim.pack prints as always. Whatever happens, no plugin is
-- left `updating`, and nothing caught is lost.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

-- What reaches the screen: whoever wraps these later calls them to print.
H.unreport()
local echoed = {} ---@type { source?: string, text: string, status?: string }[]
local echo = vim.api.nvim_echo
---@diagnostic disable-next-line: duplicate-set-field
vim.api.nvim_echo = function(chunks, history, o)
  local text = table.concat(vim.tbl_map(function(c)
    return c[1]
  end, chunks))
  echoed[#echoed + 1] = { source = o and o.source, text = text, status = o and o.status }
  return echo(chunks, history, o)
end
local printer = vim.api.nvim_echo

---@param source string
---@return integer
local function count(source)
  return #vim.tbl_filter(function(e)
    return e.source == source
  end, echoed)
end
---@param pattern string
---@return pep.Message?
local function kept(pattern)
  return (
    vim.iter(pep.messages()):find(function(m) ---@param m pep.Message
      return m.msg:find(pattern) ~= nil
    end)
  )
end
local function idle()
  H.wait(function()
    return not require('pep.disk').busy() and vim.api.nvim_echo == printer
  end, 'vim.pack to end, and its wrapper to go', 15000)
  vim.wait(50)
end

local src, dir = H.own('gamma')
local beta_src, beta_dir = H.own('beta.nvim')
pep.setup({
  confirm = false,
  disable_runtime = { 'nope_one', 'nope_two' },
  addons = { messages = true },
  specs = {
    {
      { src, name = 'gamma', cmd = 'GammaGo' },
      { beta_src, name = 'beta.nvim', cmd = 'BetaGo' },
      { H.src('alpha.nvim'), cmd = 'AlphaCmd' },
    },
  },
})
H.ready()
local during_startup = vim.deepcopy(H.notes)

H.after_startup(function()
  -- Startup: vim.pack installed during init.lua. Nothing shows until it is over, then one
  -- line for all of it.
  H.eq(during_startup, {}, 'nothing while Neovim starts')
  H.wait(function()
    return #H.notes > 0
  end, 'the startup message')
  H.eq(#H.notes, 1, 'one message')
  H.eq(
    H.notes[1].msg:find('^pep: disable_runtime: .*%(%+2 more, :Pep messages%)$') ~= nil,
    true,
    'the worst, and how many'
  )
  H.eq({ H.notes[1].level, H.notes[1].msg:find('\n') }, { vim.log.levels.WARN }, 'on one line')
  H.eq(count('vim.pack'), 0, "vim.pack's install printed nothing itself")
  local said = kept('^Installing plugins')
  H.eq(said and { said.source, said.kind, said.status }, { 'vim.pack', 'progress', 'success' }, 'but was caught')
  H.eq(kept('^installed 3 plugins') ~= nil, true, "pep's own report is kept too")
  H.eq(kept('^installed gamma$') ~= nil, true, 'and each step')

  -- An update: one progress line of pep's, and how it ended.
  H.notes, echoed = {}, {}
  H.commit(dir, 'one')
  vim.cmd('Pep! update')
  H.wait(function()
    return H.noted('^pep: updated 1 plugin: gamma')
  end, 'the update', 15000)
  idle()
  H.eq(count('vim.pack'), 0, 'nothing from vim.pack itself')
  H.eq(count('pep') > 0, true, 'a progress line instead')
  H.eq(
    vim.iter(echoed):any(function(e) ---@param e { source?: string, text: string, status?: string }
      return e.text:find('gamma') ~= nil
    end),
    false,
    'without names'
  )
  H.eq(echoed[#echoed].status, 'success', 'which ended')
  H.eq(#H.notes, 1, 'and one message')
  H.eq(H.plugin('gamma').activity, nil, 'gamma is done updating')

  -- One whose checkout fails: vim.pack never says PackChanged for it.
  H.commit(beta_dir, 'two')
  local disk = require('pep.disk')
  local lock = vim.fs.joinpath(disk.dir, 'beta.nvim', '.git', 'index.lock')
  vim.fn.writefile({}, lock)
  vim.cmd('Pep! update beta.nvim')
  H.wait(function()
    return H.noted('1 plugin failed: beta%.nvim')
  end, 'the failed update', 15000)
  idle()
  H.eq(H.plugin('beta.nvim').activity, nil, 'a failed one is not left updating')
  vim.fn.delete(lock)

  -- The review tab: what it applies comes after the call is over.
  echoed = {}
  H.task(
    ---@async
    function()
      disk.update({ 'beta.nvim' }, {})
    end
  )
  H.eq(vim.bo.filetype, 'nvim-pack', 'the review tab')
  vim.wait(50)
  H.eq(vim.api.nvim_echo ~= printer, true, 'still listening')
  vim.cmd.write()
  idle()
  H.eq(count('vim.pack'), 0, 'what it applied printed nothing')
  H.eq(kept('^updated beta%.nvim$') ~= nil, true, 'and was kept')
  H.eq(H.plugin('beta.nvim').activity, nil, 'beta is done updating')

  -- Notices are kept only. A notifier set up meanwhile stays.
  H.notes = {}
  local theirs = function() end
  local before = vim.notify
  vim.api.nvim_create_autocmd('PackChanged', {
    once = true,
    callback = function()
      vim.notify = theirs
    end,
  })
  H.task(
    ---@async
    function()
      disk.del({ 'alpha.nvim' }, { force = true })
    end
  )
  idle()
  H.eq(vim.notify, theirs, 'the new notifier is in place')
  vim.notify = before

  -- Levels, and what others say.
  pep.addon('messages', { level = vim.log.levels.ERROR, progress = false })
  H.notes, echoed = {}, {}
  events.report('a warning', vim.log.levels.WARN)
  events.report('an error', vim.log.levels.ERROR)
  vim.notify('vim.pack: not from a call of pep', vim.log.levels.WARN)
  H.wait(function()
    return #H.notes == 2
  end, 'the error')
  H.eq(H.notes[1].msg, 'vim.pack: not from a call of pep', 'outside a call nothing is caught')
  H.eq(H.notes[2].msg, 'pep: an error', 'only the error shows')
  H.eq(kept('^a warning$') ~= nil, true, 'the warning is kept')

  vim.cmd('Pep messages')
  H.eq(vim.bo.filetype, 'pep-messages', 'a split')
  H.eq(vim.api.nvim_buf_get_lines(0, -2, -1, false)[1]:find('ERROR  pep       an error$') ~= nil, true, 'newest last')
  vim.cmd.bwipeout()

  -- Off in the middle of an update: what it caught still shows, and the rest is
  -- vim.pack's own again.
  pep.addon('messages', true)
  H.notes, echoed = {}, {}
  H.commit(dir, 'three')
  vim.api.nvim_create_autocmd('PackChangedPre', {
    once = true,
    callback = function()
      events.report('said just before', vim.log.levels.WARN)
      pep.addon('messages', false)
      H.eq(pep.messages, nil, 'off')
    end,
  })
  vim.cmd('Pep! update gamma')
  H.wait(function()
    return H.noted('^pep: updated 1 plugin: gamma')
  end, 'the update', 15000)
  idle()
  H.eq(H.noted('^pep: said just before$'), true, 'what was in the queue is shown')
  H.eq(
    vim.iter(echoed):any(function(e) ---@param e { source?: string, text: string, status?: string }
      return e.source == 'vim.pack' and e.text:find('^Applying updates') ~= nil and e.status == 'success'
    end),
    true,
    'vim.pack prints for itself'
  )
  H.eq(H.plugin('gamma').activity, nil, 'and gamma is done')

  -- Off: untouched.
  echoed = {}
  H.commit(dir, 'four')
  vim.cmd('Pep! update gamma')
  H.wait(function()
    return count('vim.pack') > 0 and not disk.busy()
  end, "vim.pack's own output", 15000)
  H.eq(count('pep'), 0, 'and nothing of ours')
end)
