-- :Pep check fetches with git of its own, not vim.pack. What it finds must be what
-- vim.pack would update to: after the check, vim.pack.get() without the network names
-- the same plugins as having an update, and the same commits, from and to. One plugin for
-- each way a spec names its target: the default branch, a branch, a tag that moved, a
-- range (an annotated tag in it, and a newer one outside it), a commit, and nothing new.
local H = dofile(vim.env.PEP_ROOT .. '/tests/helpers.lua')
local pep = require('pep')
local events = require('pep.events')

local git = { 'git', '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'tag.gpgsign=false' }
---@param dir string
---@param ... string
---@return string
local function sh(dir, ...)
  return H.sh(vim.list_extend(vim.list_slice(git), { ... }), dir)
end

local default_src, default_dir = H.own('gamma')
local branch_src, branch_dir = H.own('alpha.nvim')
local tag_src, tag_dir = H.own('beta.nvim')
local range_src, range_dir = H.own('delta.nvim')
local commit_src, commit_dir = H.own('oncy')
local still_src = H.own('opy')

-- What the specs name has to be there before the first install.
sh(branch_dir, 'branch', 'side')
sh(tag_dir, 'tag', 'v1.0.0')
sh(range_dir, 'tag', 'v1.0.0')
local pinned = sh(commit_dir, 'rev-parse', 'HEAD')

local checked
events.on('Checked', function(d)
  checked = d
end)
pep.setup({
  confirm = false,
  addons = false,
  specs = {
    {
      { default_src, name = 'gamma', event = 'User Never' },
      { branch_src, name = 'alpha.nvim', branch = 'side', event = 'User Never' },
      { tag_src, name = 'beta.nvim', tag = 'v1.0.0', event = 'User Never' },
      { range_src, name = 'delta.nvim', version = vim.version.range('1.*'), event = 'User Never' },
      { commit_src, name = 'oncy', commit = pinned, event = 'User Never' },
      { still_src, name = 'opy', event = 'User Never' },
    },
  },
})

H.after_startup(function()
  -- Upstream moves on.
  H.commit(default_dir, 'default one')
  H.commit(default_dir, 'default two')

  sh(branch_dir, 'checkout', '-q', 'side')
  H.commit(branch_dir, 'on side')
  sh(branch_dir, 'checkout', '-q', '-')
  H.commit(branch_dir, 'on the default branch, which `side` does not follow')

  -- A tag moved to another commit: only `fetch --tags --force` brings it along.
  H.commit(tag_dir, 'retagged')
  sh(tag_dir, 'tag', '-f', 'v1.0.0')

  H.commit(range_dir, 'one point one')
  sh(range_dir, 'tag', '-a', '-m', 'annotated', 'v1.1.0')
  local in_range = sh(range_dir, 'rev-parse', 'v1.1.0^{commit}')
  H.commit(range_dir, 'two')
  sh(range_dir, 'tag', 'v2.0.0')

  H.commit(commit_dir, 'past the pin')

  vim.cmd('Pep check')
  H.wait(function()
    return checked ~= nil
  end, 'the check to end', 15000)
  H.eq(checked.failed, {}, 'every fetch went through')

  -- vim.pack's own word, from what pep's fetch brought: no network of its own.
  local theirs = {} ---@type table<string, { from: string, to: string }>
  local all = {} ---@type string[]
  for _, d in ipairs(vim.pack.get(nil, { offline = true })) do
    all[#all + 1] = d.spec.name
    if d.rev ~= d.rev_to then
      theirs[d.spec.name] = { from = d.rev, to = d.rev_to }
    end
  end
  table.sort(all)
  H.eq(all, { 'alpha.nvim', 'beta.nvim', 'delta.nvim', 'gamma', 'oncy', 'opy' }, 'vim.pack has every plugin')

  local ours = {} ---@type table<string, { from: string, to: string }>
  for name, u in pairs(pep.updates()) do
    ours[name] = { from = u.from, to = u.to }
  end

  -- Not two empty lists that agree: each that moved upstream has an update.
  H.eq(checked.updates, { 'alpha.nvim', 'beta.nvim', 'delta.nvim', 'gamma' }, 'what the check found')
  -- Sorted: the keys of a table come in no order.
  local function keys(t)
    local res = vim.tbl_keys(t)
    table.sort(res)
    return res
  end
  H.eq(keys(ours), keys(theirs), 'the same plugins have an update')
  for name, t in pairs(theirs) do
    H.eq(ours[name], t, ('%s: the same commits, from and to'):format(name))
  end
  H.eq(theirs['delta.nvim'].to, in_range, 'a range: the newest tag in it, its commit and not the tag object')
  H.eq(pep.updates().gamma.commits, 2, 'gamma is two commits behind')
end)
