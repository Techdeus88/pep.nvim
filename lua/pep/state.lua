local events = require('pep.events')
local log = require('pep.log')

local M = {}

---@alias pep.State
---| 'registered' a record, not yet checked against the disk
---| 'disabled'   `enabled` or `cond` is false, turned off this session, or only off plugins need it
---| 'pending'    on disk, waiting for its moment: now, later or a trigger
---| 'loading'
---| 'loaded'
---| 'failed'     install or load failed; `failed_in` says which

---@type number|nil  ms from the host's `start_time` to UIEnter, i.e. time to a usable editor
M.startup_ms = nil

---@alias pep.Load 'now'|'later'|'now_if_args'|'later_if_args'|'trigger'
---@alias pep.When 'now'|'later'|'trigger'
---@alias pep.Activity 'installing'|'updating'|'deleting'|'building'|'checking'|'getting'

---@class pep.Step
---@field ok boolean
---@field ms number

---@class pep.Plugin
---@field name string
---@field src string
---@field dir? string a local plugin's folder: vim.pack never installs, updates or deletes it
---@field version? string|vim.VersionRange
---@field spec vim.pack.Spec as declared
---@field dep_only? boolean only seen as another plugin's dependency so far
---@field data pep.Data normalized pep fields, see spec.lua
---@field load pep.Load as declared
---@field when pep.When resolved at startup: now_if_args becomes now or later,
---later_if_args becomes later or now, trigger becomes trigger or later
---@field deps string[] names, loaded before this one
---@field rank? integer where it comes in the load order, dependencies first (graph.lua)
---@field cut? table<string, true> dependencies not waited for, to break a cycle (graph.lua)
---@field very_lazy? true a trigger plugin also queued for `later`: VeryLazy beside other events
---@field triggers? table<string, any[]> handler name -> parsed values, see handler.lua
---@field armed? table<string, true> handlers set up and not yet removed
---@field origin? { file: string, index?: integer } where the spec was declared
---@field path? string set once vim.pack reports the plugin on disk
---@field rev? string checked-out commit, from vim.pack
---@field got? vim.pack.PlugData what pep.get() was told of it last, until a fetch or an update changes that
---@field deleted? true deleted from disk this session; installs again on the next start
---@field state pep.State
---@field activity? pep.Activity
---@field percent? integer how far its install, check or update is, from git; reset as its activity changes
---@field build_log? string[] the last build's output, newest last; streams in while a shell build runs
---@field reason? string what loaded or disabled it: 'event BufReadPost', 'dep of x', 'cond'
---@field cond_override? true turned on with pep.enable(): `cond` is ignored this session
---@field task? { load?: vim.async.Task, build?: vim.async.Task } the plugin's own tasks, see async.lua
---@field err? string
---@field failed_in? 'install'|'load'
---@field order? integer load sequence number
---@field load_ms? number how long its own load took: packadd and config, not its dependencies
---@field load_times? { packadd: number, config: number } load_ms, in its two parts
---@field step? string the part of its load that runs now: init, packadd, opts, config or after
---@field steps? table<string, pep.Step> how each part went, by name
---@field built? pep.Step how its last build this session went
---@field opts_used? table the opts config or setup() received
---@field main_used? string the module whose setup() was called

---@type table<string, pep.Plugin>
M.plugins = {}

M.list = {} -- declaration order

-- Every move a plugin may make. Anything else is a bug in pep and raises.
---@type table<pep.State, table<pep.State, true>>
local allowed = {
  registered = { pending = true, disabled = true, failed = true },
  pending = { loading = true, disabled = true },
  loading = { loaded = true, failed = true },
  -- Lua modules cannot be unloaded, so a loaded plugin stays loaded.
  loaded = {},
  -- A failed install goes back through the disk check; a failed load retries.
  failed = { registered = true, pending = true },
  -- Turned on this session: checked against the disk like a new plugin.
  disabled = { registered = true },
}

--- Add a record to the registry. spec.lua dedupes first, so a name seen twice is a bug.
---@param p pep.Plugin
---@return pep.Plugin
function M.add(p)
  if M.plugins[p.name] then
    error(('pep: %s registered twice'):format(p.name), 2)
  end
  p.state = 'registered'
  M.plugins[p.name] = p
  M.list[#M.list + 1] = p
  log.debug('state', '%s: registered (#%d)', p.name, #M.list)
  if events.has('Register') then
    events.emit('Register', { plugin = p })
  end
  return p
end

--- Whether `p` may move to `to` from where it is now.
---@param p pep.Plugin
---@param to pep.State
---@return boolean
function M.can(p, to)
  return allowed[p.state][to] == true
end

--- Move a plugin to another state.
---@param p pep.Plugin
---@param to pep.State
---@param reason? string
---@return boolean changed false when it was already there
function M.set(p, to, reason)
  local from = p.state
  if from == to then
    return false
  end
  if not allowed[from][to] then
    error(('%s cannot go from %s to %s'):format(p.name, from, to), 2)
  end
  p.state = to
  log.debug('state', '%s: %s -> %s%s', p.name, from, to, reason and (' (' .. reason .. ')') or '')
  if reason then
    p.reason = reason
  end
  if to == 'failed' then
    p.failed_in = from == 'loading' and 'load' or 'install'
  end
  if events.has('State') then
    events.emit('State', { plugin = p, from = from, to = to, reason = reason })
  end
  return true
end

--- Mark the disk work happening to a plugin, or nil when it ends.
---@param p pep.Plugin
---@param what? pep.Activity
function M.activity(p, what)
  local from = p.activity
  if from == what then
    return
  end
  p.activity, p.percent = what, nil
  log.debug('state', '%s: activity %s -> %s', p.name, from or 'none', what or 'none')
  if events.has('Activity') then
    events.emit('Activity', { plugin = p, from = from, to = what })
  end
end

return M
