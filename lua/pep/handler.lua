-- When plugins load. Each plugin waits on its `when`:
--   now     loaded in the startup pass, in declaration order
--   later   queued, loaded once the UI is up, a few at a time
--   trigger loaded by its handlers: event, ft, cmd, keys, or a custom one
-- Handlers are organized by trigger, not by plugin: one autocmd, stub command
-- or stub mapping per key, with every plugin waiting on it behind it.

local async = require('pep.async')
local events = require('pep.events')
local spec = require('pep.spec')
local state = require('pep.state')
local log = require('pep.log')

local api, uv = vim.api, vim.uv

local M = {}

---@class pep.Handler
---@field parse? fun(value: any): any[] spec value -> list of values; default wraps one value in a list
---@field arm fun(p: pep.Plugin, values: any[]) set up what loads the plugin
---@field disarm? fun(p: pep.Plugin, values: any[], loading?: boolean) remove it; `loading`: it is about to load
---@field loaded? fun(p: pep.Plugin, values: any[]) after a successful load

---@type table<string, pep.Handler>
M.handlers = {}

-- Milliseconds of `later` loading per event-loop tick, so typing stays responsive.
M.budget = 5

---@param v any
---@return any[]
local function list(v)
  if v == nil then
    return {}
  end
  return type(v) == 'table' and v or { v }
end

-- When each trigger first fired, as a `vim.uv.hrtime()` value, by the reason it gives its
-- plugins: `event BufReadPost`, `cmd Telescope`, `keys <leader>ff`. One whose plugins all
-- loaded some other way first is gone by then, and never gets here.
---@type table<string, integer>
M.fired = {}

--- Load a plugin: its load task, the one under way or a new one.
---@param p pep.Plugin
---@param reason string
---@return vim.async.Task
function M.fire(p, reason)
  M.fired[reason] = M.fired[reason] or uv.hrtime()
  -- Required here, not at the top: loader.lua requires this file.
  return require('pep.loader').load(p, reason)
end

--- The plugins behind a trigger, in declaration order: kept in a table by name,
--- which `pairs` walks in no particular order.
---@param set? table<string, pep.Plugin>
---@return pep.Plugin[]
local function ordered(set)
  return require('pep.graph').sort(vim.tbl_values(set or {}))
end

--- Load several plugins, then run `replay` once, after the last one. A plugin that
--- stays pending was vetoed (LoadPre): its trigger is still armed, so replaying it
--- would land on the same stub again. One that failed has no stub left, so a replayed
--- key would run as the keys themselves. The replay runs only when some plugin loaded,
--- which is when the trigger has something real to run.
---
--- A task of the trigger's own, awaiting each plugin's load task. When nothing has to
--- wait (no build running), it has finished before this returns, and so has the replay.
---@param plugins pep.Plugin[]
---@param reason string
---@param replay fun()
---@return vim.async.Task
local function fire_all(plugins, reason, replay)
  log.debug('trigger', '%s fired: load %s', reason, plugins)
  return async.spawn(
    'pep ' .. reason,
    ---@async
    function()
      local moved = #plugins == 0
      for _, p in ipairs(plugins) do
        async.pawait(M.fire(p, reason))
        moved = moved or p.state == 'loaded'
      end
      if moved then
        async.main()
        log.debug('trigger', '%s: replay', reason)
        replay()
      else
        log.debug('trigger', '%s: nothing loaded, no replay', reason)
      end
    end
  )
end

---@param label string
---@param fn function
local function try(label, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then
    events.report(('%s: %s'):format(label, err), vim.log.levels.ERROR)
  end
end

-- event / ft ---------------------------------------------------------------

---@type table<string, { id: integer, plugins: table<string, pep.Plugin> }> "Event pattern" -> autocmd
local autocmds = {}

-- The runtime applies a filetype's ftplugin, indent and syntax files from these groups.
local filetype_groups = { 'filetypeplugin', 'filetypeindent', 'syntaxset' }

--- Autocmds defined from Vimscript have no id, so they are told apart by what they are.
---@param au table an item of nvim_get_autocmds()
---@return integer|string
local function autocmd_key(au)
  return au.id or table.concat({ tostring(au.group), au.pattern or '', tostring(au.command) }, '\0')
end

---@class pep.Seen the autocmds of an event before a plugin loads
---@field keys table<integer|string, true>
---@field groups table<integer, true> groups that had any

---@param event string
---@return pep.Seen
local function autocmd_ids(event)
  local seen = { keys = {}, groups = {} }
  for _, au in ipairs(api.nvim_get_autocmds({ event = event })) do
    seen.keys[autocmd_key(au)] = true
    if au.group then
      seen.groups[au.group] = true
    end
  end
  return seen
end

--- Whether an autocmd's pattern matches what the event fired for. A pattern with no
--- slash matches the file's tail, as Neovim does: `Cargo.toml` for /a/b/Cargo.toml.
---@param pattern string
---@param match string
---@return boolean
local function pattern_matches(pattern, match)
  local re = vim.fn.glob2regpat(pattern)
  return vim.fn.match(match, re) >= 0 or not pattern:find('/') and vim.fn.match(vim.fs.basename(match), re) >= 0
end

--- Run `fn` in a buffer, and return what it does. Where the cursor is when the buffer is
--- gone: something else on the event deleted it, a dashboard on VimEnter say. And as it is
--- in the current one: nvim_buf_call() would put that back if `fn` shows another, as a
--- dashboard or a file tree does.
---@param buf integer
---@param fn fun(): any
---@return any
local function in_buf(buf, fn)
  if buf ~= api.nvim_get_current_buf() and api.nvim_buf_is_valid(buf) then
    return api.nvim_buf_call(buf, fn)
  end
  return fn()
end

--- Whether an event is about its buffer: with that gone, there is nothing left to handle,
--- and the buffer you are in is another file. VimEnter or User only happen in one.
---@param event string
---@return boolean
local function about_buffer(event)
  return event:find('^Buf') ~= nil or event:find('^File') ~= nil or event:find('^Lsp') ~= nil or event == 'Syntax'
end

--- Run only the autocmds that appeared since `seen`, so no other handler of the
--- event runs twice. From sarcina's replay.lua.
---@param event string
---@param args vim.api.keyset.create_autocmd.callback_args
---@param seen pep.Seen
local function replay_event(event, args, seen)
  local ran = {}
  if not api.nvim_buf_is_valid(args.buf) then
    if about_buffer(event) then
      log.debug('handler', 'replay %s: its buffer %d is gone', event, args.buf)
      return
    end
    args = vim.tbl_extend('force', args, { buf = api.nvim_get_current_buf() })
  end
  for _, au in ipairs(api.nvim_get_autocmds({ event = event })) do
    if about_buffer(event) and not api.nvim_buf_is_valid(args.buf) then
      -- One of them deleted it.
      return
    end
    local applies = au.buflocal and (au.buf or au['buffer']) == args.buf
      or not au.buflocal and pattern_matches(au.pattern, args.match or '')
    if applies and not seen.keys[autocmd_key(au)] then
      if au.group and not au.buflocal and not seen.groups[au.group] then
        -- A group the plugin just made: Neovim runs it, each autocmd in the script
        -- that defined it, so a Vimscript one can still call its s: functions.
        if not ran[au.group] then
          ran[au.group] = true
          try('replaying ' .. event, in_buf, args.buf, function()
            api.nvim_exec_autocmds(event, {
              group = au.group,
              pattern = args.match ~= '' and args.match or nil,
              modeline = false,
              data = args.data,
            })
          end)
        end
      elseif type(au.callback) == 'function' then
        -- Called directly, so what Neovim does after a callback is up to us: delete
        -- a `once` autocmd, or one whose callback returns true.
        local given = vim.tbl_extend('force', args, { id = au.id, group = au.group })
        local ok, res = pcall(in_buf, args.buf, function()
          return au.callback(given)
        end)
        if not ok then
          events.report(('replaying %s: %s'):format(event, res), vim.log.levels.ERROR)
        end
        if au.id and (au.once or (ok and res == true)) then
          pcall(api.nvim_del_autocmd, au.id)
        end
      elseif au.command and au.command ~= '' then
        try('replaying ' .. event, in_buf, args.buf, function()
          vim.cmd(au.command)
        end)
        if au.id and au.once then
          pcall(api.nvim_del_autocmd, au.id)
        end
      end
    end
  end
end

-- For triggers of your own that load a plugin in the middle of an event: take
-- seen(event) before it loads, then replay(event, args, seen) runs only what it added.
M.seen, M.replay = autocmd_ids, replay_event

-- What an open file has been through, in the order Neovim fires them.
local file_events = { 'BufReadPre', 'BufReadPost', 'BufNewFile', 'FileType', 'BufWinEnter', 'BufEnter', 'LspAttach' }

---@return integer[]
local function open_files()
  return vim.tbl_filter(function(buf)
    local name = api.nvim_buf_get_name(buf)
    return api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == '' and name ~= '' and vim.fn.isdirectory(name) == 0
  end, api.nvim_list_bufs())
end

--- The events an open file has had. A hidden buffer gets its BufWinEnter and BufEnter
--- for real once you show it, as one in another window gets its BufEnter.
---@param buf integer
---@return vim.api.keyset.create_autocmd.callback_args[]
local function past_events(buf)
  local name, ft = api.nvim_buf_get_name(buf), vim.bo[buf].filetype
  local past = {}
  local function had(event, match, data)
    past[#past + 1] = { event = event, buf = buf, file = name, match = match, data = data }
  end
  if uv.fs_stat(name) then
    had('BufReadPre', name)
    had('BufReadPost', name)
  else
    had('BufNewFile', name)
  end
  if ft ~= '' then
    had('FileType', ft)
  end
  if #vim.fn.win_findbuf(buf) > 0 then
    had('BufWinEnter', name)
  end
  if buf == api.nvim_get_current_buf() then
    had('BufEnter', name)
  end
  -- Not vim.lsp, which loads it: with no client yet, nothing has.
  local lsp = package.loaded['vim.lsp']
  for _, client in ipairs(lsp and lsp.get_clients({ bufnr = buf }) or {}) do
    had('LspAttach', name, { client_id = client.id })
  end
  return past
end

--- Call before something loads late. The function it returns gives the autocmds added
--- since the events that files already open have had.
---@return fun()
function M.catch_up()
  log.debug('handler', 'catch_up: noting the autocmds there before')
  local seen = {}
  for _, event in ipairs(file_events) do
    seen[event] = autocmd_ids(event)
  end
  return function()
    for _, buf in ipairs(open_files()) do
      for _, args in ipairs(past_events(buf)) do
        -- An autocmd just replayed may have closed the file.
        if api.nvim_buf_is_loaded(buf) then
          in_buf(buf, function()
            replay_event(args.event, args, seen[args.event])
          end)
        end
      end
    end
  end
end

--- Whether a plugin that loaded since `before` (a loader.loads() count) has ftdetect
--- scripts: only those folders are looked in, not the whole runtimepath.
---@param before integer
---@return boolean
local function new_ftdetect(before)
  for _, p in ipairs(state.list) do
    local path = p.order and p.order > before and (p.path or p.dir)
    if path and #vim.fn.glob(path .. '/ftdetect/*.{vim,lua}', false, true) > 0 then
      return true
    end
  end
  return false
end

--- A plugin loaded after a buffer got its filetype may bring ftdetect scripts and
--- ftplugin, indent and syntax files. Detect again if ftdetect scripts appeared, then
--- run the runtime's own FileType groups for every buffer of that filetype.
---@param ft string
---@param loads_before integer loader.loads() before the plugins loaded
local function refresh_filetype(ft, loads_before)
  local detect = new_ftdetect(loads_before)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      api.nvim_buf_call(buf, function()
        if detect and vim.bo.buftype == '' then
          vim.cmd('filetype detect')
        end
        if vim.bo.filetype == ft then
          for _, g in ipairs(filetype_groups) do
            pcall(api.nvim_exec_autocmds, 'FileType', { group = g, buffer = buf, modeline = false })
          end
        end
      end)
    end
  end
end

---@param key string "Event" or "Event pattern"
---@param args vim.api.keyset.create_autocmd.callback_args
local function on_event(key, args)
  local a = autocmds[key]
  if not a then
    return
  end
  local event = args.event
  local seen = autocmd_ids(event)
  local loads = event == 'FileType' and require('pep.loader').loads()
  fire_all(ordered(a.plugins), 'event ' .. key, function()
    replay_event(event, args, seen)
    if loads then
      refresh_filetype(args.match, loads)
    end
  end)
end

M.handlers.event = {
  arm = function(p, keys)
    for _, key in ipairs(keys) do
      local a = autocmds[key]
      if not a then
        local event, pattern = key:match('^(%S+)%s*(.*)$')
        a = { plugins = {} }
        a.id = api.nvim_create_autocmd(event, {
          pattern = pattern ~= '' and pattern or nil,
          desc = 'pep: load on ' .. key,
          -- So what a config does fires its own autocmds: a colorscheme, a filetype.
          nested = true,
          callback = function(args)
            on_event(key, args)
          end,
        })
        autocmds[key] = a
      end
      a.plugins[p.name] = p
    end
  end,
  disarm = function(p, keys)
    for _, key in ipairs(keys) do
      local a = autocmds[key]
      if a then
        a.plugins[p.name] = nil
        if not next(a.plugins) then
          pcall(api.nvim_del_autocmd, a.id)
          autocmds[key] = nil
        end
      end
    end
  end,
}

M.handlers.ft = {
  parse = function(v)
    return vim.tbl_map(function(ft)
      return 'FileType ' .. ft
    end, list(v))
  end,
  arm = M.handlers.event.arm,
  disarm = M.handlers.event.disarm,
}

-- cmd -----------------------------------------------------------------------

---@type table<string, table<string, pep.Plugin>> command -> plugins
local cmds = {}
local cmd_desc = 'pep: load on :'

--- Whether a command is pep's stub. Neovim 0.12 has its description in `definition`.
---@param def table from nvim_get_commands
---@param name string
---@return boolean
local function is_stub(def, name)
  return (def.desc or def.definition) == cmd_desc .. name
end
M.is_cmd_stub = is_stub

--- The replayed command's own error, a missing argument say: not pep's, so it shows
--- where Neovim shows one you typed, on the command line, as Neovim words it. It is
--- logged too, with `shown` set so nothing shows it again.
---@param err string
local function command_error(err)
  local msg = err:match('Vim%b():(.*)$') or err:match('Vim:(.*)$') or err
  api.nvim_echo({ { msg } }, true, { err = true })
  events.report(msg, vim.log.levels.ERROR, nil, { source = 'command', shown = true })
end

---@param name string
---@param args vim.api.keyset.create_user_command.command_args
local function on_cmd(name, args)
  fire_all(ordered(cmds[name]), 'cmd ' .. name, function()
    local range = args.range == 2 and (args.line1 .. ',' .. args.line2)
      or args.range == 1 and tostring(args.line1)
      or ''
    -- As text, the way it was typed: fargs would lose escaped spaces and a register.
    local line = ('%s%s%s%s%s'):format(
      args.mods ~= '' and (args.mods .. ' ') or '',
      range,
      name,
      args.bang and '!' or '',
      args.args ~= '' and (' ' .. args.args) or ''
    )
    local ok, err = pcall(vim.cmd --[[@as function]], line)
    if not ok then
      command_error(tostring(err))
    end
  end)
end

M.handlers.cmd = {
  arm = function(p, names)
    local defs = api.nvim_get_commands({})
    for _, name in ipairs(names) do
      -- A command of yours or another plugin's stays: one with a Lua callback could
      -- not be put back when the stub goes, as a mapping can.
      if defs[name] and not is_stub(defs[name], name) then
        local msg = '`%s`: `:%s` already exists, so it does not load the plugin'
        events.report(msg:format(p.name, name), vim.log.levels.WARN, p.name)
      else
        cmds[name] = cmds[name] or {}
        cmds[name][p.name] = p
        api.nvim_create_user_command(name, function(args)
          on_cmd(name, args)
        end, {
          nargs = '*',
          bang = true,
          range = true,
          -- Completing the command loads the plugin, then asks the real command.
          complete = function(_, line)
            -- Not waited for: a load that needs nothing is done before fire_all() returns;
            -- one that must wait completes on a later <Tab>.
            fire_all(ordered(cmds[name]), 'cmd ' .. name, function() end)
            -- Still this stub (a load under way, or LoadPre cancelled it):
            -- asking again would land here, forever.
            local def = api.nvim_get_commands({})[name]
            if not def or is_stub(def, name) then
              return {}
            end
            return vim.fn.getcompletion(line, 'cmdline')
          end,
          desc = cmd_desc .. name,
        })
      end
    end
  end,
  disarm = function(p, names, loading)
    for _, name in ipairs(names) do
      local c = cmds[name]
      if c then
        c[p.name] = nil
        -- Only our stub: another plugin may have defined the real command meanwhile.
        local def = api.nvim_get_commands({})[name]
        local ours = def and is_stub(def, name)
        if loading and def and not ours then
          local msg = '`%s`: its command `:%s` was defined by something else before it loaded'
          events.report(msg:format(p.name, name), vim.log.levels.WARN, p.name)
        end
        if not next(c) then
          cmds[name] = nil
          if ours then
            api.nvim_del_user_command(name)
          end
        end
      end
    end
  end,
}

-- keys ----------------------------------------------------------------------

-- Passed to vim.keymap.set for a mapping that has an rhs. From sarcina's keys.lua.
local map_options = { 'desc', 'silent', 'noremap', 'remap', 'nowait', 'expr', 'unique', 'script', 'buffer' }

---@class pep.ParsedKey
---@field lhs string
---@field rhs? string|function
---@field modes string[]
---@field opts vim.keymap.set.Opts
---@field fts? string[] only in buffers of these filetypes, as lazy.nvim's `ft` on a key

---@type table<string, table<string, pep.Plugin>> "mode lhs" -> plugins
local stubs = {}
---@type table<string, { fn: function, prev?: table }> "mode lhs" -> the stub mapped there, and the mapping it replaced
local stub_maps = {}

--- Whether a stub is still mapped: you or a plugin may have mapped the key since.
---@param mode string
---@param fn function the stub's callback
---@return boolean
local function is_key_stub(mode, fn)
  local ok, maps = pcall(api.nvim_get_keymap, mode)
  if not ok then
    return true
  end
  return vim.iter(maps):any(function(m)
    return rawget(m, 'callback') == fn
  end)
end

--- vim.keymap.set, reporting a failure instead of raising it: one bad key never stops
--- the plugin's other keys from being mapped.
---@param p pep.Plugin
---@param mode string|string[]
---@param lhs string
---@param rhs string|function
---@param opts vim.keymap.set.Opts
---@return boolean ok
local function set_map(p, mode, lhs, rhs, opts)
  local ok, err = pcall(vim.keymap.set, mode, lhs, rhs, opts)
  if not ok then
    local modes = type(mode) == 'table' and table.concat(mode) or mode
    local msg = ('`%s`: cannot map `%s` (%s): %s'):format(p.name, lhs, modes, err)
    events.report(msg, vim.log.levels.ERROR, p.name)
  end
  return ok
end

-- Modes where a register and a count can come before a key.
local counted = { n = true, x = true, v = true, o = true }

---@param mode string
---@param lhs string
---@param plugins? table<string, pep.Plugin> default: every plugin behind the global stub
local function on_key(mode, lhs, plugins)
  -- What came before the key: "a, a count, and in operator-pending mode the
  -- operator itself, which ends when this stub returns without a motion.
  local prefix = ''
  if counted[mode] then
    prefix = '"' .. vim.v.register .. (vim.v.count > 0 and tostring(vim.v.count) or '')
    if mode == 'o' then
      prefix = prefix .. vim.v.operator
    end
  end
  fire_all(ordered(plugins or stubs[mode .. ' ' .. lhs]), 'keys ' .. lhs, function()
    -- Fed again with remapping, so the mapping the plugin or its spec just made runs.
    api.nvim_feedkeys(prefix .. vim.keycode(lhs), 'mit', false)
  end)
end

--- The buffers open now whose filetype is one of `fts`.
---@param fts string[]
---@return integer[]
local function buffers_of(fts)
  return vim.tbl_filter(function(b)
    return api.nvim_buf_is_loaded(b) and vim.list_contains(fts, vim.bo[b].filetype)
  end, api.nvim_list_bufs())
end

--- Run `fn(buf)` for each buffer of the key's filetypes: those open now, and each one
--- that gets one of them later, until the returned autocmd is deleted.
---@param k pep.ParsedKey
---@param fn fun(buf: integer)
---@return integer autocmd
local function each_ft_buffer(k, fn)
  local au = api.nvim_create_autocmd('FileType', {
    pattern = k.fts,
    callback = function(ev)
      fn(ev.buf)
    end,
  })
  for _, b in ipairs(buffers_of(k.fts or {})) do
    fn(b)
  end
  return au
end

---@class pep.FtStub a key with `ft`: its own stub in each buffer of those filetypes
---@field au? integer the FileType autocmd that maps it in new buffers
---@field maps table<integer, table<string, { fn: function, prev?: table }>> buffer -> mode -> stub

---@type table<string, pep.FtStub> "plugin mode... lhs" -> its stubs
local ft_stubs = {}

---@param p pep.Plugin
---@param k pep.ParsedKey
---@return string
local function ft_id(p, k)
  return p.name .. ' ' .. table.concat(k.modes, ',') .. ' ' .. k.lhs
end

--- Map a key with `ft` as a stub in each buffer of its filetypes: buffer-local, so in
--- any other buffer the key stays as it was.
---@param p pep.Plugin
---@param k pep.ParsedKey
local function arm_ft(p, k)
  local id = ft_id(p, k)
  if ft_stubs[id] then
    return
  end
  local entry = { maps = {} } ---@type pep.FtStub
  ft_stubs[id] = entry
  entry.au = each_ft_buffer(k, function(buf)
    entry.maps[buf] = entry.maps[buf] or {}
    for _, mode in ipairs(k.modes) do
      if not entry.maps[buf][mode] then
        -- A buffer-local mapping of this key, from an ftplugin say, comes back after.
        local prev = api.nvim_buf_call(buf, function()
          return vim.fn.maparg(k.lhs, mode, false, true)
        end)
        local fn = function()
          on_key(mode, k.lhs, { [p.name] = p })
        end
        local opts = { buffer = buf, desc = k.opts.desc or ('pep: load ' .. p.name) }
        if set_map(p, mode, k.lhs, fn, opts) then
          entry.maps[buf][mode] = { fn = fn, prev = next(prev) and prev.buffer == 1 and prev or nil }
        end
      end
    end
  end)
end

---@param p pep.Plugin
---@param k pep.ParsedKey
---@param loading? boolean
local function disarm_ft(p, k, loading)
  local id = ft_id(p, k)
  local entry = ft_stubs[id]
  if not entry then
    return
  end
  ft_stubs[id] = nil
  pcall(api.nvim_del_autocmd, entry.au)
  for buf, modes in pairs(entry.maps) do
    for mode, stub in pairs(modes) do
      local ok, maps = pcall(api.nvim_buf_get_keymap, buf, mode)
      local ours = ok and vim.iter(maps):any(function(m)
        return rawget(m, 'callback') == stub.fn
      end)
      if ours then
        pcall(vim.keymap.del, mode, k.lhs, { buffer = buf })
        if stub.prev then
          pcall(api.nvim_buf_call, buf, function()
            vim.fn.mapset(mode, false, stub.prev)
          end)
        end
      elseif loading and ok then
        local msg = '`%s`: its key `%s` was mapped by something else before it loaded'
        events.report(msg:format(p.name, k.lhs), vim.log.levels.WARN, p.name)
      end
    end
  end
end

M.handlers.keys = {
  parse = function(v)
    local res = {}
    for _, k in ipairs(list(v)) do
      if type(k) == 'string' then
        res[#res + 1] = { lhs = k, modes = { 'n' }, opts = {} }
      elseif type(k) == 'table' and type(k[1]) == 'string' then
        local opts = {}
        for _, o in ipairs(map_options) do
          opts[o] = k[o]
        end
        local fts = k.ft and list(k.ft)
        res[#res + 1] = { lhs = k[1], rhs = k[2], modes = list(k.mode or 'n'), opts = opts, fts = fts }
      end
    end
    return res
  end,
  arm = function(p, keys)
    for _, k in ipairs(keys) do
      if k.fts then
        arm_ft(p, k)
      end
      for _, mode in ipairs(k.fts and {} or k.modes) do
        local id = mode .. ' ' .. k.lhs
        stubs[id] = stubs[id] or {}
        stubs[id][p.name] = p
        if not stub_maps[id] then
          local prev = vim.fn.maparg(k.lhs, mode, false, true)
          local fn = function()
            on_key(mode, k.lhs)
          end
          if set_map(p, mode, k.lhs, fn, { desc = k.opts.desc or ('pep: load ' .. p.name) }) then
            -- A mapping of yours the stub replaces comes back when the stub goes.
            stub_maps[id] = { fn = fn, prev = next(prev) and prev.buffer == 0 and prev or nil }
          else
            -- No stub there, so nothing for disarm to undo or report.
            stubs[id] = nil
          end
        end
      end
    end
  end,
  disarm = function(p, keys, loading)
    for _, k in ipairs(keys) do
      if k.fts then
        disarm_ft(p, k, loading)
      end
      for _, mode in ipairs(k.fts and {} or k.modes) do
        local id = mode .. ' ' .. k.lhs
        if stubs[id] then
          stubs[id][p.name] = nil
          local stub = stub_maps[id]
          -- Only our stub: you or another plugin may have mapped the key meanwhile.
          local ours = stub and is_key_stub(mode, stub.fn)
          if loading and stub and not ours then
            local msg = '`%s`: its key `%s` was mapped by something else before it loaded'
            events.report(msg:format(p.name, k.lhs), vim.log.levels.WARN, p.name)
          end
          if not next(stubs[id]) then
            stubs[id] = nil
            stub_maps[id] = nil
            if stub and ours then
              pcall(vim.keymap.del, mode, k.lhs)
              if stub.prev then
                pcall(vim.fn.mapset, mode, false, stub.prev)
              end
            end
          end
        end
      end
    end
  end,
  -- Keys with an rhs are mappings the spec defines, once the plugin is there. One with
  -- `ft` is buffer-local, in each buffer of those filetypes, now and later.
  loaded = function(p, keys)
    for _, k in ipairs(keys) do
      if k.rhs ~= nil and k.fts then
        each_ft_buffer(k, function(buf)
          set_map(p, k.modes, k.lhs, k.rhs, vim.tbl_extend('force', k.opts, { buffer = buf }))
        end)
      elseif k.rhs ~= nil then
        set_map(p, k.modes, k.lhs, k.rhs, k.opts)
      end
    end
  end,
}

-- now / later -------------------------------------------------------------

-- Both queues hold plugins and your own functions (pep.now, pep.later).
---@type (pep.Plugin|function)[]
local now_queue = {}
---@type (pep.Plugin|function)[]
local later_queue = {}
---@type vim.async.Task? the one task working through later_queue
local later_task
local later_done = false
local started = false

--- Held while a first start's batch waits for the UI, so `now` functions run after
--- the plugins they may require are installed. init.lua sets it.
M.held = false

--- The function each pep.time() wrapper calls, so a wrapped function is still
--- named by where you wrote it, not by the wrapper in pep.
---@type table<function, function>
M.wraps = setmetatable({}, { __mode = 'k' })

--- Run one of your functions, protected: an error is reported, and the rest go on.
---@param when 'now'|'later'
---@param fn function
local function run(when, fn)
  local src = fn
  while M.wraps[src] do
    src = M.wraps[src]
  end
  local info = debug.getinfo(src, 'S')
  local where = ('%s:%d'):format(vim.fs.basename(info.short_src), info.linedefined)
  local t = uv.hrtime()
  log.debug('handler', '%s function at %s', when, where)
  local ok, err = xpcall(fn, events.traceback)
  log.debug(
    'handler',
    '%s function at %s: %s in %.1fms',
    when,
    where,
    ok and 'done' or 'failed',
    (uv.hrtime() - t) / 1e6
  )
  if not ok then
    events.report(('%s function at %s failed: %s'):format(when, where, err), vim.log.levels.ERROR)
  end
  if events.has('Run') then
    events.emit('Run', { when = when, where = where, ok = ok, ms = (uv.hrtime() - t) / 1e6, err = err })
  end
end

--- Work through the `later` queue, M.budget ms at a time, letting the editor run between,
--- so typing stays responsive. Plugins added meanwhile join the same pass.
---@async
local function drain()
  log.debug('later', 'queue: %d to go', #later_queue)
  local i = 1
  local start = uv.hrtime()
  while i <= #later_queue do
    local x = later_queue[i]
    i = i + 1
    if type(x) == 'function' then
      run('later', x)
    elseif x.state == 'pending' and (x.when == 'later' or x.very_lazy) then
      -- Skipped: a plugin loaded meanwhile, as a dependency say, or moved off `later` by add().
      -- Not awaited: one waiting for its build does not hold up the rest.
      M.fire(x, 'later')
    else
      log.debug('later', '%s: skipped, %s', x.name, x.state)
    end
    if (uv.hrtime() - start) / 1e6 >= M.budget then
      log.debug('later', 'budget of %dms spent at %d of %d: the editor runs a tick', M.budget, i - 1, #later_queue)
      async.tick()
      start = uv.hrtime()
    end
  end
  log.debug('later', 'queue done')
  later_queue = {}
  if not later_done then
    later_done = true
    events.emit('Later')
  end
end

local function start_drain()
  -- While a first-start batch waits, so does the queue; start() runs again after it.
  if M.held or (later_task and not later_task:completed()) then
    log.debug('later', 'queue not started: %s', M.held and 'held for the first start' or 'already working')
    return
  end
  later_task = async.spawn(
    'pep later',
    ---@async
    function()
      -- A tick first: the editor draws before the first `later` plugin.
      async.tick()
      drain()
    end
  )
end

--- Read the arguments Neovim reads: none after `--`, which only names files, nor after
--- `-l` and its script. `-s` is silent mode only after `-e` or `-E`; before them it
--- names a script file.
---@param argv string[]
---@return boolean ui false when Neovim never gets one: headless, silent Ex mode or `-l`
---@return boolean embed
local function scan(argv)
  local ex, embed = false, false
  for _, a in ipairs(argv) do
    if a == '--' then
      break
    elseif a == '--headless' or a == '-l' or a == '-es' or a == '-Es' or (ex and a == '-s') then
      return false, embed
    end
    ex = ex or a == '-e' or a == '-E'
    embed = embed or a == '--embed'
  end
  return true, embed
end

--- Whether a UI will attach, so UIEnter will fire. Headless Neovim never gets one,
--- nor does silent Ex mode or a `-l` script. An embedded one, which a GUI or the
--- terminal UI starts, has its UI attached before init.lua runs; with none by then,
--- it is driven without one.
---@param argv? string[] default: v:argv
---@param uis? integer how many UIs are attached; default: now
---@return boolean
function M.ui_coming(argv, uis)
  local ui, embed = scan(argv or vim.v.argv)
  return ui and ((uis or #api.nvim_list_uis()) > 0 or not embed)
end

--- Load the `now` plugins, run the `now` functions waiting for them, then wait for
--- the UI to work through the `later` queue. init.lua calls this once all plugins
--- are armed; plugins and functions added after it start right away.
---
--- Nothing here waits: a `now` load that needs nothing finishes before this returns, and
--- one waiting for a build or an awaiting config finishes when that does.
function M.start()
  local first = not started
  started = true
  local q = now_queue
  now_queue = {}
  log.debug('handler', 'start: %d now items, %d later items, held %s', #q, #later_queue, tostring(M.held))
  local plugins = vim.tbl_filter(function(x)
    return type(x) ~= 'function'
  end, q)
  for _, x in ipairs(require('pep.graph').sort(plugins)) do
    if x.state == 'pending' then
      M.fire(x, 'now')
    end
  end
  -- After the plugins, so a function can require() them.
  for _, x in ipairs(q) do
    if type(x) == 'function' then
      if M.held then
        log.debug('handler', 'now function waits for the first start')
        now_queue[#now_queue + 1] = x
      else
        run('now', x)
      end
    end
  end
  if vim.v.vim_did_enter == 1 then
    return start_drain()
  elseif not first then
    -- An add() while init.lua still runs: the autocmd below is already waiting.
    return
  end
  -- With no UI coming there is no UIEnter; VimEnter is the moment there.
  log.debug('later', 'queue starts at %s', M.ui_coming() and 'UIEnter' or 'VimEnter')
  api.nvim_create_autocmd(M.ui_coming() and 'UIEnter' or 'VimEnter', { once = true, callback = start_drain })
end

--- Run `fn` now: at once once startup has run, else right after the `now` plugins.
---@param fn function
function M.now(fn)
  if started and not M.held then
    return run('now', fn)
  end
  now_queue[#now_queue + 1] = fn
end

--- Run `fn` later: in the `later` queue once the UI is up, in turn with plugins.
---@param fn function
---@param opts? { replay?: boolean } replay: the autocmds `fn` adds also run for files already open
function M.later(fn, opts)
  if opts and opts.replay then
    local inner = fn
    fn = function()
      local catch_up = M.catch_up()
      inner()
      catch_up()
    end
    M.wraps[fn] = inner
  end
  later_queue[#later_queue + 1] = fn
  if started and vim.v.vim_did_enter == 1 then
    start_drain()
  end
end

--- `now` when Neovim started with a file argument, `later` when it did not.
---@param fn function
function M.now_if_args(fn)
  if vim.fn.argc(-1) > 0 then
    M.now(fn)
  else
    M.later(fn)
  end
end

--- `later` when Neovim started with a file argument, `now` when it did not.
---@param fn function
function M.later_if_args(fn)
  if vim.fn.argc(-1) > 0 then
    M.later(fn)
  else
    M.now(fn)
  end
end

-- registry ------------------------------------------------------------------

--- Add a trigger. Its name is also its spec field.
---@param name string
---@param h pep.Handler
function M.register(name, h)
  M.handlers[name] = h
  spec.field(name)
end

--- Read the trigger fields of a `trigger` plugin into `p.triggers`.
---@param p pep.Plugin
function M.parse(p)
  if p.when ~= 'trigger' then
    return
  end
  local t
  for name, h in pairs(M.handlers) do
    local v = p.data[name]
    if v ~= nil and v ~= false then
      local values = (h.parse or list)(v)
      if #values > 0 then
        t = t or {}
        t[name] = values
      end
    end
  end
  p.triggers = t
end

---@param hook 'arm'|'disarm'|'loaded'
---@param name string handler
---@param p pep.Plugin
---@param loading? boolean for disarm: the plugin is about to load
local function call(hook, name, p, loading)
  local fn = M.handlers[name][hook]
  if fn then
    try(('%s %s of `%s`'):format(hook, name, p.name), fn, p, p.triggers[name], loading)
  end
end

---@param p pep.Plugin
local function queue_later(p)
  later_queue[#later_queue + 1] = p
  if started and vim.v.vim_did_enter == 1 then
    start_drain()
  end
end

--- Set up what loads a pending plugin, by its `when`.
---@param p pep.Plugin
function M.arm(p)
  if p.when == 'now' then
    log.debug('handler', '%s: arm: now', p.name)
    now_queue[#now_queue + 1] = p
  elseif p.when == 'later' then
    log.debug('handler', '%s: arm: later', p.name)
    queue_later(p)
  else
    -- No triggers: it loads when a plugin that depends on it does, or by hand.
    M.parse(p)
    log.debug('handler', '%s: arm: triggers %s', p.name, p.triggers or 'none, it loads with a dependent')
    p.armed = {}
    for name in pairs(p.triggers or {}) do
      -- Marked first, so a partly failed arm is still undone.
      p.armed[name] = true
      call('arm', name, p)
    end
    -- VeryLazy beside other events: `later` loads it if none of them fired first.
    -- The queue skips it once a trigger has loaded it.
    if p.very_lazy then
      queue_later(p)
    end
  end
end

--- Remove a plugin's stubs. With `loading`, right before it loads, a stub that
--- something else replaced meanwhile is reported: that trigger never loaded the plugin.
---@param p pep.Plugin
---@param loading? boolean
function M.disarm(p, loading)
  if p.armed and next(p.armed) then
    log.debug('handler', '%s: disarm %s%s', p.name, vim.tbl_keys(p.armed), loading and ', it loads' or '')
  end
  for name in pairs(p.armed or {}) do
    call('disarm', name, p, loading)
  end
  p.armed = nil
end

--- Let each of the plugin's handlers finish up after it loaded.
---@param p pep.Plugin
function M.loaded(p)
  for name in pairs(p.triggers or {}) do
    call('loaded', name, p)
  end
  -- A plugin that loads on its own has no triggers, but the mappings its spec defines are still its own.
  local keys = p.data.keys
  if p.when ~= 'trigger' and keys then
    local k = M.handlers.keys
    try(('loaded keys of `%s`'):format(p.name), k.loaded, p, k.parse(keys))
  end
end

return M
