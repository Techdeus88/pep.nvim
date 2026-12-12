-- git for pep's own checks, in tasks. vim.pack runs its own git; this is for what it
-- does not do: fetch in the background, and read where an update would move a repo.

local async = require('pep.async')
local log = require('pep.log')

local M = {}

--- Run git the way vim.pack does: no auto-gc messages, no GIT_DIR from outside.
---@async
---@param args string[]
---@param cwd string
---@param opts? { timeout?: integer, stderr?: fun(err?: string, data?: string), group?: boolean }
---@return vim.SystemCompleted
function M.run(args, cwd, opts)
  local env = vim.fn.environ()
  env.GIT_DIR, env.GIT_WORK_TREE, env.GIT_INDEX_FILE = nil, nil, nil
  local cmd = vim.list_extend({ 'git', '-c', 'gc.auto=0' }, args)
  opts = vim.tbl_extend('force', { cwd = cwd, text = true, env = env, clear_env = true }, opts or {})
  return async.system(cmd, opts)
end

-- What git says when the network, not the repo, failed: worth trying again. A missing
-- repo or a refused login is not, and fails at once.
local transient = {
  'could not resolve host',
  'temporary failure in name resolution',
  'network is unreachable',
  'failed to connect',
  'connection timed out',
  'operation timed out',
  'connection reset',
  'connection refused',
  'the remote end hung up unexpectedly',
  'early eof',
  'unexpected disconnect',
  'rpc failed',
  'gnutls',
  'ssl_read',
  'ssl_error',
  'http/2 stream',
  'requested url returned error: 5',
  'internal server error',
  'service unavailable',
}

--- Whether a git command failed in a way that may pass on another try: the network.
---@param r vim.SystemCompleted
---@return boolean
function M.transient(r)
  if r.code == 0 then
    return false
  end
  -- vim.system's own timeout: SIGTERM, exit 124.
  if r.code == 124 then
    return true
  end
  local err = (r.stderr or ''):lower()
  for _, s in ipairs(transient) do
    if err:find(s, 1, true) then
      return true
    end
  end
  return false
end

--- Tries a fetch gets, and the wait before the second, for a failure that may pass.
M.fetch_retry = { tries = 3, delay = 1000 }

--- Fetch with vim.pack's arguments: tags too, and conflicting tags follow the remote. A
--- fetch the network failed is tried again (M.fetch_retry); one the repo failed is not.
---@async
---@param cwd string
---@param stderr? fun(err?: string, data?: string) gets git's progress
---@return vim.SystemCompleted
function M.fetch(cwd, stderr)
  local quiet = stderr and '--progress' or '--quiet'
  local args = { 'fetch', quiet, '--tags', '--force', '--recurse-submodules=yes', 'origin' }
  return async.retry(
    { tries = M.fetch_retry.tries, delay = M.fetch_retry.delay, again = M.transient },
    ---@async
    function()
      return M.run(args, cwd, { timeout = 45000, stderr = stderr })
    end
  )
end

---@async
---@param ref string
---@param cwd string
---@return string? sha
local function rev_parse(ref, cwd)
  local r = M.run({ 'rev-parse', '--verify', '--quiet', ref .. '^{commit}' }, cwd)
  return r.code == 0 and vim.trim(r.stdout or '') or nil
end

---@class pep.Refs
---@field branches string[] the remote's branches, its default first
---@field tags string[] newest version first

---@param stdout string
---@return pep.Refs refs
---@return table<string, string> commits by branch, as origin/<name>, and by tag
local function read_refs(stdout)
  local branches, tags, commits = {}, {}, {}
  local default
  for line in stdout:gmatch('[^\n]+') do
    local ref, sha, peeled, symref = line:match('^(%S+)\t(%x+)\t(%x*)\t(%S*)$')
    local branch = ref and ref:match('^refs/remotes/origin/(.+)$')
    local tag = ref and ref:match('^refs/tags/(.+)$')
    if branch then
      commits['origin/' .. branch] = sha
    end
    if branch == 'HEAD' then
      default = symref:match('^refs/remotes/origin/(.+)$')
    elseif branch then
      branches[#branches + 1] = branch
    elseif tag then
      tags[#tags + 1] = tag
      commits[tag] = peeled ~= '' and peeled or sha
    end
  end
  table.sort(branches, function(a, b)
    if (a == default) ~= (b == default) then
      return a == default
    end
    return a < b
  end)
  return { branches = branches, tags = tags }, commits
end

--- The newest tag in a range, as vim.pack picks it.
---@param tags string[]
---@param range vim.VersionRange
---@return string?
local function newest(tags, range)
  local best, best_ver
  for _, tag in ipairs(tags) do
    local ver = vim.version.parse(tag, { strict = true })
    if ver and range:has(ver) and (not best_ver or ver > best_ver) then
      best, best_ver = tag, ver
    end
  end
  return best
end

---@class pep.Look
---@field refs pep.Refs
---@field rev? string checked-out commit
---@field rev_to? string the commit vim.pack would update to

--- What a repo is at and, from what was last fetched, where an update would move it.
---@async
---@param path string
---@param version? string|vim.VersionRange
---@return pep.Look
function M.look(path, version)
  local format = '--format=%(refname)%09%(objectname)%09%(*objectname)%09%(symref)'
  local r = M.run({ 'for-each-ref', '--sort=-v:refname', format, 'refs/remotes/origin', 'refs/tags' }, path)
  local refs, commits = read_refs(r.stdout or '')
  local rev_to
  if version == nil then
    rev_to = commits['origin/HEAD']
  elseif type(version) == 'string' then
    rev_to = commits['origin/' .. version] or commits[version]
  else
    rev_to = commits[newest(refs.tags, version)]
  end
  local rev = rev_parse('HEAD', path)
  if not rev_to and type(version) == 'string' then
    rev_to = rev_parse(version, path)
  end
  log.debug(
    'git',
    'look %s: at %s, %s gives %s',
    vim.fs.basename(path),
    rev or '?',
    version == nil and 'the default branch' or tostring(version),
    rev_to or 'nothing'
  )
  return { refs = refs, rev = rev, rev_to = rev_to }
end

---@class pep.At
---@field tags string[] the tags on the commit, newest version first
---@field branch? string the branch `version` names, or the default one with no version

--- The names of the commit a repo is at.
---@async
---@param path string
---@param version? string|vim.VersionRange
---@return pep.At
function M.at(path, version)
  local tags = M.run({ 'tag', '--points-at', 'HEAD', '--sort=-v:refname' }, path).stdout or ''
  local branch
  if version == nil then
    local r = M.run({ 'symbolic-ref', '--short', '--quiet', 'refs/remotes/origin/HEAD' }, path)
    branch = (r.stdout or ''):match('^origin/(%S+)')
  elseif type(version) == 'string' then
    local r = M.run({ 'show-ref', '--verify', '--quiet', 'refs/remotes/origin/' .. version }, path)
    branch = r.code == 0 and version or nil
  end
  return { tags = vim.split(tags, '\n', { trimempty = true }), branch = branch }
end

--- Whether `ancestor` is in the history of HEAD.
---@async
---@param ancestor string
---@param path string
---@return boolean
function M.is_ancestor(ancestor, path)
  return M.run({ 'merge-base', '--is-ancestor', ancestor, 'HEAD' }, path).code == 0
end

return M
