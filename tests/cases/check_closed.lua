-- A check that is closed, or fails, ends like any other for whoever shows it, says it
-- checked nothing, and does not count as a full one: the next that is due fetches again.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep, async, events = require('pep'), require('pep.async'), require('pep.events')
local git = require('pep.git')

local file = vim.fs.joinpath(vim.fn.stdpath('state') --[[@as string]], 'pep', 'state.json')
pep.setup({
  confirm = false,
  addons = { components = true },
  specs = { { { H.src('gamma'), cmd = 'GammaGo' }, { H.src('alpha.nvim'), cmd = 'AlphaCmd' } } },
})

---@return integer? nil: not there, or being written
local function last()
  local ok, saved = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(file), '\n'))
  end)
  return ok and saved.checker.last_check or nil
end

H.after_startup(function()
  local seen, progress = {}, nil
  for _, name in ipairs({ 'Checking', 'Checked' }) do
    events.on(name, function(d)
      seen[#seen + 1] = { name, #d.names }
    end)
  end
  events.on('Progress', function(d)
    progress = d.status
  end)
  -- The first start keeps its own time: let it, then put an old one in its place.
  H.wait(function()
    return last() ~= nil
  end, 'the first start to keep its time')

  ---@param how string
  ---@param fetch async fun()
  ---@param act fun(task: vim.async.Task)
  local function ends(how, fetch, act)
    H.write(file, { '{"checker":{"last_check":1}}' })
    seen, progress = {}, nil
    git.fetch = fetch
    local task = pep.check()
    act(task)
    H.wait(function()
      return task:completed()
    end, how .. ': to end')
    H.eq(seen, { { 'Checking', 2 }, { 'Checked', 0 } }, how .. ': it ends, with nothing checked')
    H.eq(progress, 'done', how .. ': and so does its progress')
    H.wait(function()
      return pep.progress() == nil
    end, how .. ': the statusline to be idle')
    H.wait(function()
      return last() == 1
    end, how .. ': the last full check to be the one before')
    for _, p in ipairs(pep.plugins()) do
      H.eq(p.activity, nil, how .. ': no plugin is still checking')
    end
  end

  ends(
    'closed',
    ---@async
    function()
      async.sleep(20000)
    end,
    function(task)
      H.wait(function()
        local p = pep.progress()
        return p ~= nil and p.kind == 'checking' and (last() or 1) ~= 1
      end, 'the check to be under way')
      task:close()
    end
  )
  H.eq(H.noted('^check: '), false, 'closing one is no error')

  ends(
    'failed',
    ---@async
    function()
      async.tick()
      error('fetch boom', 0)
    end,
    function() end
  )
  H.wait(function()
    return H.noted('^check: .*fetch boom')
  end, 'the error to be told')
end)
