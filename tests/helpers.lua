-- Shared by every case: put pep on the runtimepath, catch what it reports,
-- and run the case's checks once startup is done.

local H = {}

H.root = assert(vim.env.PEP_ROOT)
H.home = vim.env.PEP_HOME
H.phase = tonumber(vim.env.PEP_PHASE)
vim.opt.rtp:prepend(H.root)
-- The cases' shell builds are POSIX commands, and on Windows pep runs builds with 'shell'.
if vim.fn.has('win32') == 1 then
  vim.o.shell, vim.o.shellcmdflag = 'sh', '-c'
end

---@type { msg: string, level: integer? }[] everything pep reported, and every vim.notify
H.notes = {}
---@diagnostic disable-next-line: duplicate-set-field
vim.notify = function(msg, level)
  H.notes[#H.notes + 1] = { msg = tostring(msg), level = level }
end
--- Stop listening to Report, so reports go where they would for a user.
H.unreport = require('pep.events').on('Report', function(d)
  H.notes[#H.notes + 1] = { msg = d.msg, level = d.level }
  d.handled = true
end, { priority = 1 })

-- The cases test pep alone; one about an add-on names it in `addons`.
require('pep').default_opts.addons = false

--- A fixture repo as a src.
---@param name string
---@return string
function H.src(name)
  return 'file://' .. vim.fs.joinpath(vim.env.PEP_FIXTURES, name)
end

--- A copy of a fixture that only this case uses, so it can add commits to it.
---@param name string
---@return string src, string dir
function H.own(name)
  local dir = vim.fs.joinpath(H.home, 'repos', name)
  if not vim.uv.fs_stat(dir) then
    vim.fn.mkdir(vim.fs.dirname(dir), 'p')
    H.sh({ 'git', 'clone', '-q', vim.fs.joinpath(vim.env.PEP_FIXTURES, name), dir })
  end
  return 'file://' .. dir, dir
end

--- Run a command; raise when it fails.
---@param cmd string[]
---@param cwd? string
---@return string stdout
function H.sh(cmd, cwd)
  local r = vim.system(cmd, { cwd = cwd, text = true }):wait()
  assert(r.code == 0, table.concat(cmd, ' ') .. '\n' .. (r.stderr or ''))
  return vim.trim(r.stdout or '')
end

--- Add an empty commit to a repo.
---@param dir string
---@param msg string
function H.commit(dir, msg)
  H.sh({
    'git',
    '-c',
    'user.name=t',
    '-c',
    'user.email=t@t',
    '-c',
    'commit.gpgsign=false',
    'commit',
    '-q',
    '--allow-empty',
    '-m',
    msg,
  }, dir)
end

function H.eq(actual, expected, what)
  if not vim.deep_equal(actual, expected) then
    error(('%s: expected %s, got %s'):format(what or 'value', vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

--- Whether anything noted matches `pattern`.
---@param pattern string
---@return boolean
function H.noted(pattern)
  for _, n in ipairs(H.notes) do
    if n.msg:find(pattern) then
      return true
    end
  end
  return false
end

---@param name string
---@return pep.Plugin
function H.plugin(name)
  return require('pep.state').plugins[name]
end

--- Run `fn` in a task and wait for it: for checks that call pep's async functions.
---@param fn async fun(): any
---@return any
function H.task(fn)
  return vim.async.run(fn):wait(10000)
end

--- Wait for setup()'s task (and any add()'s) to register and start everything.
function H.ready()
  local pep = require('pep')
  H.wait(function()
    return pep.ready():completed()
  end, 'setup() to finish', 30000)
end

--- Wait until `cond` holds, or fail after `ms`.
---@param cond fun(): boolean
---@param what string
---@param ms? integer
function H.wait(cond, what, ms)
  if not vim.wait(ms or 5000, cond, 10) then
    error('timed out waiting for ' .. what, 2)
  end
end

--- Type keys as the user would, then let scheduled redraws run.
---@param keys string
function H.press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), 'xt', false)
  vim.wait(30)
end

--- The plugin a line of the drawer is the row of.
---@param line string
---@return string?
function H.row_name(line)
  -- An icon, a word while pep works on it, the name. The summary has numbers there.
  local rest = line:gsub('✓', ' '):match('^   %s*[\128-\255]+ (%S.*)$')
  for _, word in ipairs({
    'installing',
    'updating',
    'building',
    'deleting',
    'checking',
    'getting',
    'loading',
    'deleted',
    -- What it just finished with, or failed to.
    'installed',
    'updated',
    'built',
    '%l+ failed',
  }) do
    rest = rest and rest:gsub('^' .. word .. ' ', '')
  end
  local name = rest and (rest .. ' '):match('^([%w_.-]+) ')
  return name and not tonumber(name) and name or nil
end

--- Let the Plugins view forget what pep just finished, as if the drawer had shown it and
--- opened again: for a case that opens it after startup installed, about something else.
function H.forget_done()
  local recent = require('pep.addons.ui.recent')
  for _, p in ipairs(require('pep').plugins()) do
    recent.show(p.name)
  end
  recent.opened()
end

--- Write `lines` to `path`; relative paths are under the config dir.
function H.write(path, lines)
  if not path:find('^/') and not path:find('^%a:[/\\]') then
    path = vim.fs.joinpath(vim.fn.stdpath('config') --[[@as string]], path)
  end
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  vim.fn.writefile(lines, path)
end

--- Run `fn` once startup is done, then exit 0, or 1 with the error on stderr.
function H.after_startup(fn)
  vim.api.nvim_create_autocmd('VimEnter', {
    once = true,
    callback = function()
      -- setup() returns before its task has read and registered everything.
      H.ready()
      -- Twice, so the `later` queue that starts on VimEnter has drained.
      vim.schedule(function()
        vim.schedule(function()
          local ok, err = xpcall(fn, debug.traceback)
          if ok then
            -- The runner passes a case only with this line, so one that exits
            -- early without running its checks fails.
            io.stdout:write('pep: case done\n')
            vim.cmd('qa!')
          else
            io.stderr:write(err, '\n', 'notes: ', vim.inspect(H.notes), '\n')
            vim.cmd('cq 1')
          end
        end)
      end)
    end,
  })
end

return H
