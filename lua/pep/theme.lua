-- Your colorscheme, setup()'s `colorscheme`: its plugin loads before every other, whatever
-- its spec says, and pep applies it right then, so what loads after finds its colors.
--
-- Its plugin is the one with a colors/ file of that name. Before that is on disk, on a
-- first start, the names of your plugins say which one it is likely to be. That is good
-- enough to install it first; to load it, pep waits for the file.

local disk = require('pep.disk')
local events = require('pep.events')
local state = require('pep.state')
local log = require('pep.log')

local api, uv = vim.api, vim.uv
local levels = vim.log.levels

local M = {}

---@type string? the colorscheme, once start() has it
M.name = nil

---@type pep.Plugin? its plugin, once found on disk
M.plugin = nil

-- Applied, or given up on: from then on your colors are yours to change.
local over = false

-- Said once that its plugin is off; pep.enable() may still turn that on.
local told = false

--- `Tokyo-Night.nvim` and `tokyonight` alike.
---@param s string
---@return string
local function norm(s)
  return (s:lower():gsub('^n?vim[-_.]', ''):gsub('[-_.]n?vim$', ''):gsub('%.lua$', ''):gsub('[^%w]', ''))
end

--- How well a name fits the colorscheme's: `tokyonight` fits `tokyonight-moon`.
---@param name string
---@return integer 0: not at all
local function fit(name)
  local want, got = norm(M.name), norm(name)
  if #got < 3 then
    return 0
  elseif want == got then
    return 1000
  end
  return vim.startswith(want, got) and #got or 0
end

--- Your plugins, the likeliest first, and how many of those are likely at all: by their own
--- name, then by their owner's, as for `catppuccin/nvim`.
---@return pep.Plugin[] list, integer likely
local function by_name()
  local list, rest, score = {}, {}, {}
  for i, p in ipairs(state.list) do
    local own, owner = fit(p.name), fit((p.src or ''):match('([^/:]+)/[^/]+$') or '')
    if own + owner > 0 then
      -- Any fit of its own name beats any owner's; the order of your specs breaks a tie.
      score[p] = own * 1e7 + owner * 1e3 - i / 1e3
      list[#list + 1] = p
    else
      rest[#rest + 1] = p
    end
  end
  table.sort(list, function(a, b)
    return score[a] > score[b]
  end)
  return vim.list_extend(list, rest), vim.tbl_count(score)
end

--- Whether the plugin on disk has the colorscheme.
---@param p pep.Plugin
---@return boolean
local function has_it(p)
  local file = vim.fs.joinpath(disk.path_of(p), 'colors', M.name)
  return uv.fs_stat(file .. '.lua') ~= nil or uv.fs_stat(file .. '.vim') ~= nil
end

--- Whether Neovim has it without a plugin: one of its own, or a file in your config.
---@return boolean
local function built_in()
  return #api.nvim_get_runtime_file(('colors/%s.{lua,vim}'):format(M.name), false) > 0
end

local function apply()
  over = true
  log.debug('theme', 'colorscheme %s', M.name)
  local ok, err = pcall(vim.cmd.colorscheme, { M.name, magic = { file = false, bar = false } })
  if not ok then
    events.report(('colorscheme `%s`: %s'):format(M.name, err), levels.ERROR, M.plugin and M.plugin.name)
  end
end

--- Take the colorscheme from setup(). It is applied the moment its plugin has loaded.
---@param name? string
function M.start(name)
  if not name or name == '' then
    return
  end
  M.name = name
  local off
  off = events.on('Load', function(d)
    if over then
      off()
    elseif d.plugin == M.plugin then
      off()
      apply()
    end
  end, { priority = 1 })
end

--- Find its plugin among those on disk, and have it load first. Called whenever specs
--- were read, since that sets when a plugin loads anew, and once a batch has installed.
---@return boolean found it was not known before: the graph has to be worked out again
function M.pick()
  if not M.name or over then
    return false
  end
  local known = M.plugin ~= nil
  if not known then
    for _, p in ipairs((by_name())) do
      if has_it(p) then
        M.plugin = p
        log.debug('theme', '%s is in %s', M.name, p.name)
        break
      end
    end
  end
  local p = M.plugin
  if p and (p.state == 'registered' or p.state == 'pending') then
    p.load, p.when, p.very_lazy = 'now', 'now', nil
  end
  return p ~= nil and not known
end

--- The plugin to load first and all it needs, or before it is on disk, the likely one.
---@return pep.Plugin[] group its dependencies first; none when no plugin is likely
function M.group()
  local first = M.plugin
  if not first and M.name and not over and not built_in() then
    local list, likely = by_name()
    for i = 1, likely do
      -- One on disk would have been found.
      if list[i].state ~= 'disabled' and not uv.fs_stat(disk.path_of(list[i])) then
        first = list[i]
        break
      end
    end
  end
  local group, seen = {}, {}
  ---@param p? pep.Plugin
  local function visit(p)
    if p and not seen[p.name] then
      seen[p.name] = true
      for _, name in ipairs(p.deps) do
        visit(state.plugins[name])
      end
      group[#group + 1] = p
    end
  end
  visit(first)
  return group
end

--- Right before the `now` plugins load: what is left to do when no plugin's load applies it.
---@param more boolean plugins are still to install: it may be in one of those
function M.settle(more)
  if not M.name or over then
    return
  end
  local p = M.plugin
  if p then
    if p.state == 'loaded' then
      apply()
    elseif p.state == 'disabled' and not told then
      told = true
      events.report(('colorscheme `%s` is not set: its plugin `%s` is off'):format(M.name, p.name), levels.WARN, p.name)
    end
  elseif built_in() then
    apply()
  elseif not more then
    local likely = M.group()
    -- What did not install has been reported, and may yet install with :Pep sync.
    if #likely == 0 then
      over = true
      events.report(('colorscheme `%s`: none of your plugins has it, nor has Neovim'):format(M.name), levels.WARN)
    end
  end
end

return M
