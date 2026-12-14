-- How far git has got with a plugin, from what it prints with --progress: the percent
-- and meter on the plugin's row while it installs, is checked or updates. vim.pack runs
-- git quietly, so while it installs or updates, watch() gives its clone, fetch and checkout
-- --progress, and keeps those lines from vim.pack, which would warn with them. A check
-- runs its own fetch, through reader().

local state = require('pep.state')

local M = {}

-- Each phase git reports, and the share of a plugin's work it spans, by what git runs.
-- vim.pack clones without the files (--filter=blob:none): its checkout downloads them,
-- which git does not report, then writes them. So an install's clone fills the meter to
-- 40%, its checkout starts at 45% and writing the files takes it the rest of the way.
local scales = {
  clone = {
    ['Counting objects'] = { 0, 5 },
    ['Compressing objects'] = { 5, 10 },
    ['Receiving objects'] = { 10, 35 },
    ['Resolving deltas'] = { 35, 40 },
  },
  -- After a clone, while it installs.
  files = { ['Updating files'] = { 45, 100 } },
  checkout = { ['Updating files'] = { 0, 100 } },
  fetch = {
    ['Counting objects'] = { 0, 10 },
    ['Compressing objects'] = { 10, 20 },
    ['Receiving objects'] = { 20, 85 },
    ['Resolving deltas'] = { 85, 100 },
  },
}
local files_start = 45

---@alias pep.progress.Scale 'clone'|'files'|'checkout'|'fetch'

-- Disk work whose row shows how far it is.
M.metered = { installing = true, checking = true, updating = true, getting = true }

--- One record git printed, as the share of the plugin's work it says is done.
---@param record string
---@param scale pep.progress.Scale what git runs
---@return integer? nil: not a phase it reports
function M.percent(record, scale)
  local phase, n = (record:gsub('^remote: ', '')):match('^(%a[%a ]*): +(%d+)%%')
  local span = scales[scale][phase]
  return span and math.floor(span[1] + (span[2] - span[1]) * tonumber(n) / 100)
end

--- Whether a record is git telling how it goes, which --quiet would have kept back.
---@param record string
---@return boolean
local function chatter(record)
  local r = record:gsub('^remote: ', '')
  return r:match('^%a[%a ]*: +%d+%%') ~= nil
    or r:match('^%a[%a ]*: +%d+, done%.') ~= nil
    or r:match('^Total %d+') ~= nil
    or r:match('^Cloning into ') ~= nil
    -- A fetch's refs: `From <url>`, then ` * [new tag]  v1 -> v1` or `   a..b  main -> origin/main`.
    or r:match('^From ') ~= nil
    or r:match('^ .* %-> ') ~= nil
    or r:match('^Fetching submodule ') ~= nil
    or vim.trim(r) == ''
end

--- Move `p`'s percent on to `n`: only forward, and only while it does disk work.
---@param p pep.Plugin
---@param n integer
function M.set(p, n)
  if M.metered[p.activity] then
    p.percent = math.max(p.percent or 0, n)
  end
end

--- A stderr handler for git run with --progress on `p`: moves its percent as git
--- reports, and keeps everything else git said.
---@param p pep.Plugin
---@param scale pep.progress.Scale what git runs
---@return fun(err?: string, data?: string) handler
---@return fun(): string said what is left of stderr, as --quiet would have printed it
function M.reader(p, scale)
  local carry, kept = '', {}
  local function take(record)
    local n = M.percent(record, scale)
    if n then
      M.set(p, n)
    elseif not chatter(record) then
      kept[#kept + 1] = (record:gsub('%s+$', ''))
    end
  end
  local function handler(_, data)
    local text = carry .. (data or '')
    local last = 0
    for record, at in text:gmatch('([^\r\n]*)[\r\n]()') do
      take(record)
      last = at
    end
    carry = text:sub(last)
    if not data and carry ~= '' then
      take(carry)
      carry = ''
    end
  end
  return handler, function()
    return #kept > 0 and (table.concat(kept, '\n') .. '\n') or ''
  end
end

--- What vim.pack runs, made to report: the plugin it is for and the command with
--- --progress. A clone and a fetch also lose --quiet, which hides the download; a checkout
--- keeps it, which hides git's advice.
---@param cmd string[]
---@param opts? table
---@return pep.Plugin? p
---@return string[]? cmd
---@return string? sub clone, fetch, checkout or submodule
local function reporting(cmd, opts)
  if type(cmd) ~= 'table' or cmd[1] ~= 'git' then
    return
  end
  local i = 2
  while cmd[i] and vim.startswith(cmd[i], '-') do
    i = i + (cmd[i] == '-c' and 2 or 1)
  end
  local sub = cmd[i]
  -- A fetch that has a reader is a check's own.
  local inside = sub == 'checkout' or sub == 'submodule' or sub == 'fetch' and not (opts and opts.stderr)
  local path = sub == 'clone' and cmd[#cmd] or inside and opts and opts.cwd
  local p = path and state.plugins[vim.fs.basename(path)]
  if not p then
    return
  end
  if sub == 'submodule' then
    return p, cmd, sub
  end
  local out = vim.list_slice(cmd)
  for j = i + 1, #out do
    if (sub == 'clone' or sub == 'fetch') and out[j] == '--quiet' then
      out[j] = '--progress'
      return p, out, sub
    end
  end
  table.insert(out, i + 1, '--progress')
  return p, out, sub
end

--- While vim.pack installs or updates: each clone, fetch and checkout it runs reports how
--- far it is on its plugin's row. A checkout that ends well is that plugin's last step. An
--- update fetches every repo before it says which it moves: until then they are `checking`.
---@param ended? fun(p: pep.Plugin, ms?: number, err?: string) called as each install ends, right
---in git's callback: with how long it took, or what git said of the step that failed
---@return fun() restore
function M.watch(ended)
  local system = vim.system
  local began = {} ---@type table<pep.Plugin, number>
  --- A git of an install that failed ends it, and so does the last one: its submodules.
  local function step(p, sub, out)
    if not ended or p.activity ~= 'installing' then
      return
    elseif out.code ~= 0 then
      local err = vim.trim(out.stderr or '')
      ended(p, nil, err ~= '' and err or ('git %s exited with %d'):format(sub, out.code))
    elseif sub == 'submodule' then
      ended(p, (vim.uv.hrtime() - (began[p] or vim.uv.hrtime())) / 1e6)
    end
  end
  local function wrapped(cmd, opts, on_exit)
    local p, args, sub = reporting(cmd, opts)
    if not (p and args and on_exit) then
      return system(cmd, opts, on_exit)
    end
    if sub == 'clone' then
      began[p] = vim.uv.hrtime()
    elseif sub == 'submodule' then
      return system(cmd, opts, function(out)
        step(p, sub, out)
        on_exit(out)
      end)
    end
    local scale = sub
    local checks = sub == 'fetch' and p.activity == nil and not vim.in_fast_event()
    if checks then
      p.got = nil
      state.activity(p, 'checking')
    end
    if sub == 'checkout' and p.activity == 'installing' then
      scale = 'files'
      M.set(p, files_start)
    end
    local handler, said = M.reader(p, scale --[[@as 'checkout'|'clone'|'fetch'|'files']])
    local o = vim.tbl_extend('force', opts or {}, { stderr = handler })
    return system(args, o, function(out)
      out.stderr = said()
      if out.code == 0 and sub == 'checkout' then
        M.set(p, 100)
      end
      step(p, sub, out)
      if checks then
        vim.schedule(function()
          if p.activity == 'checking' then
            state.activity(p, nil)
          end
        end)
      end
      on_exit(out)
    end)
  end
  vim.system = wrapped
  return function()
    if vim.system == wrapped then
      vim.system = system
    end
  end
end

return M
