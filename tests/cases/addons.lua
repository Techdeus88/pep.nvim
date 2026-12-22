-- Add-ons: one is a running task. On, off, replaced and with options, in setup() and later;
-- what it set up goes when it ends; one that fails takes nothing with it.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local addon, async, events = require('pep.addon'), require('pep.async'), require('pep.events')

package.preload['my.messages'] = function()
  ---@async
  return function(me)
    me.offer('messages', function()
      return 'mine'
    end)
  end
end

local saw, inside = {}, false
local closed = false
pep.default_opts.addons = { stats = true, messages = true }
pep.setup({
  confirm = false,
  addons = {
    stats = false,
    messages = 'my.messages',
    clock = {
      use = function(me, opts)
        me.offer('clock', function()
          return opts
        end)
        me.command('clock', {
          run = function(args, bang)
            saw.command = { args, bang }
          end,
          complete = function()
            return { 'tick', 'tock' }
          end,
        })
        me.defer(function()
          closed = true
        end)
        for name, d in me.events('LoadPre', 'Load') do
          saw[#saw + 1] = name .. ' ' .. d.plugin.name
          saw.inside = saw.inside or inside
        end
      end,
      blink = true,
    },
    broken = function()
      error('no luck')
    end,
    gone = 'no.such.module',
  },
  specs = { { { H.src('alpha.nvim'), load = 'now' }, { H.src('beta.nvim'), cmd = 'BetaGo' } } },
})

H.after_startup(function()
  -- From setup().
  H.eq({ type(pep.stats), pep.messages() }, { 'function', 'mine' }, 'one replaced; stats() is core')
  H.eq(pep.clock(), { blink = true }, 'options, without `use`')
  H.eq(H.noted('^add%-on `broken` failed, and is off: .*no luck'), true, 'one that fails at its start')
  H.eq(H.noted('^add%-on `gone` does not load: there is no module `no%.such%.module`$'), true, 'one that is not there')
  H.eq({ addon.running.broken, addon.running.gone }, {}, 'neither is on')
  H.eq(H.plugin('alpha.nvim').state, 'loaded', 'and plugins load all the same')
  H.wait(function()
    return #saw == 2
  end, 'its events')
  H.eq({ saw[1], saw[2] }, { 'LoadPre alpha.nvim', 'Load alpha.nvim' }, 'from before the first load, in order')

  -- Never inside pep's call.
  inside = true
  pep.load('beta.nvim')
  inside = false
  H.eq({ H.plugin('beta.nvim').state, #saw }, { 'loaded', 2 }, 'loaded, and the add-on has yet to hear')
  H.wait(function()
    return #saw == 4
  end, 'it to hear')
  H.eq(saw.inside, false, 'it never ran inside the load')

  -- A command of its own, then off.
  H.eq(vim.fn.getcompletion('Pep cl', 'cmdline'), { 'clean', 'clock' }, 'its command completes')
  H.eq(vim.fn.getcompletion('Pep clock t', 'cmdline'), { 'tick', 'tock' }, 'and so do its arguments')
  vim.cmd('Pep! clock a b')
  H.eq(saw.command, { { 'a', 'b' }, true }, 'it runs')
  H.eq(pep.addon('clock', false), false, 'off')
  H.eq({ pep.clock, addon.commands.clock, addon.running.clock, closed }, { nil, nil, nil, true }, 'all of it is gone')
  H.eq({ events.has('LoadPre'), events.has('Load') }, { false, false }, 'nothing listens')
  H.eq(#require('pep.command').complete('clock', 'Pep clock'), 0, 'nor completes')

  -- Clashes, and taking over one of pep's commands.
  local function clash(me)
    me.offer('setup', function() end)
  end
  H.eq(pep.addon('clash', clash), false, 'what pep has cannot be replaced')
  H.eq(H.noted('`pep.setup` is there already'), true, 'and it says so')
  local bare = 0
  H.eq(
    pep.addon('ui', function(me)
      me.command('', {
        run = function()
          bare = bare + 1
        end,
      })
    end),
    true,
    'on at any time'
  )
  vim.cmd('Pep')
  H.eq(bare, 1, 'the bare :Pep is its own')
  pep.addon('ui', false)
  vim.cmd('Pep')
  H.eq(bare, 1, "and pep's again after")

  -- Failing later: in an event, and in a task beside it.
  local alive = { beside = true }
  pep.addon('late', function(me)
    me.offer('late', function() end)
    for _ in me.events('Synced') do
      error('in an event')
    end
  end)
  pep.addon('beside', function(me)
    me.task(
      'work',
      ---@async
      function()
        async.tick()
        error('in a task')
      end
    )
    me.defer(function()
      alive.beside = false
    end)
  end)
  events.emit('Synced')
  H.wait(function()
    return H.noted('^add%-on `late` failed, and is off: .*in an event')
      and H.noted('^add%-on `beside` failed in work: .*in a task')
  end, 'both reports')
  H.eq({ pep.late, alive.beside }, { nil, true }, 'the first is off, the second still on')

  -- Questions: answered; the add-on stopped, or failed, before it had an answer.
  local confirms = 0
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.fn.confirm = function()
    confirms = confirms + 1
    return 1
  end
  ---@param how 'yes'|'wait'|'fail'
  local function asker(how)
    return function(me)
      me.answer(
        'Ask',
        ---@async
        function(d)
          async.sleep(10)
          if how == 'wait' then
            async.sleep(60000)
          elseif how == 'fail' then
            error('cannot ask')
          end
          return d.verb == 'Delete'
        end
      )
    end
  end
  local req = { verb = 'Delete', names = { 'x' }, question = 'Delete x?' }
  local function ask()
    local res
    async.spawn('ask', function()
      res = pep.ask(req)
    end)
    return function()
      H.wait(function()
        return res ~= nil
      end, 'the answer')
      return res
    end
  end
  pep.addon('asks', asker('yes'))
  H.eq({ ask()(), confirms }, { true, 0 }, 'its answer')
  pep.addon('asks', asker('wait'))
  local answer = ask()
  vim.wait(50)
  H.eq(confirms, 0, 'pep waits for it')
  pep.addon('asks', false)
  H.eq({ answer(), confirms }, { true, 1 }, 'turned off before it answered: pep asks')
  pep.addon('asks', asker('fail'))
  H.eq({ ask()(), confirms }, { true, 2 }, 'failed: pep asks')
  H.eq(
    vim.iter(H.notes):any(function(n) ---@param n { msg: string }
      return n.msg:find('answering Ask failed: .*cannot ask') ~= nil
    end),
    true,
    'and says it failed'
  )

  -- One that turns itself off as it starts.
  H.eq(
    pep.addon('brief', function(me)
      me.offer('brief', function() end)
      addon.stop('brief')
    end),
    false,
    'on and off again'
  )
  H.eq({ pep.brief, addon.running.brief }, {}, 'leaves nothing')
end)
