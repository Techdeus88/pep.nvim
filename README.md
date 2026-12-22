# pep.nvim

An async plugin manager for Neovim, built on `vim.pack`.

pep comes in two halves:

- **The core** installs, builds, loads, checks and updates your plugins. It is complete on
  its own.
- **The add-ons** show you what the core is doing: a drawer, messages, statistics and
  statusline parts. Each one can be configured, turned off, or replaced with yours.

You see one plugin manager. Underneath, the core never depends on an add-on, so you can turn
off every one of them and still have a working setup.

- [How it fits together](#how-it-fits-together)
- [Install](#install)
- [Quick start](#quick-start)
- [The core](#the-core)
- [The add-ons](#the-add-ons)
- [Core and add-ons together](#core-and-add-ons-together)
- [Options](#options)
- [Lua API](#lua-api)
- [Events](#events)
- [Coming from lazy.nvim](#coming-from-lazynvim)
- [When something goes wrong](#when-something-goes-wrong)
- [Development](#development)

The full reference is in the help file: `:help pep`.

## How it fits together

```text
  your specs
      │
      ▼
┌───────────────────────── core ─────────────────────────┐
│ read specs → install → build → load → check → update   │
│                  │                                     │
│                  └── vim.pack: clones, lockfile, disk  │
└──────────┬──────────────────────────────────▲──────────┘
           │ events, reports                  │ public API and :Pep
           ▼                                  │
┌──────────────────────── add-ons ────────────┴──────────┐
│ ui                 messages              components    │
│ the drawer         what you see          statusline    │
└────────────────────────────────────────────────────────┘
```

| Part | Its job |
|---|---|
| `vim.pack` | Owns the disk: clones, checkouts, the lockfile, deleting |
| pep's core | Owns the session: what to install, what to load and when, builds, checks, commands |
| Add-ons | Listen to the core and show it, or call its public API on your behalf |

Everything pep waits for runs in a `vim.async` task, so a fetch or a shell build does not hold
up your editor. There are two exceptions: `pep.load()` waits for its answer because you asked for
one, and `vim.pack` itself holds Neovim for a moment while it moves checkouts.

## Install

You need `git` and a Neovim that has both `vim.pack` and `vim.async` (0.13 or later). pep says so
and stays off if either is missing.

Put this at the top of your `init.lua`:

```lua
local path = vim.fn.stdpath('data') .. '/site/pack/core/opt/pep.nvim'
if not vim.uv.fs_stat(path) then
  vim.fn.system({ 'git', 'clone', '--filter=blob:none', 'https://github.com/Techdeus88/pep.nvim', path })
end
vim.cmd.packadd('pep.nvim')
```

That is `vim.pack`'s own folder, so pep is one of your plugins there: in the lockfile, checked and
updated with the rest. Clone it there instead of
calling `vim.pack.add()` yourself: the first `vim.pack` call of a session installs everything in
your lockfile, and pep should be the one to make it.

Run `:helptags ALL` once to get `:help pep`.

## Quick start

```lua
-- init.lua, after the lines above
vim.g.mapleader = ' '

require('pep').setup({
  colorscheme = 'tokyonight',
  specs = { import = 'plugins' },
})
```

```lua
-- lua/plugins/editor.lua
return {
  { 'folke/tokyonight.nvim' },

  -- Loads once the UI is up, then calls require('mini.ai').setup({ n_lines = 200 })
  { 'nvim-mini/mini.ai', opts = { n_lines = 200 } },

  -- Loads on its command or its key
  {
    'nvim-telescope/telescope.nvim',
    deps = { 'nvim-lua/plenary.nvim' },
    cmd = 'Telescope',
    keys = { { '<leader>ff', '<cmd>Telescope find_files<cr>', desc = 'Find files' } },
  },
}
```

Start Neovim. It asks before installing what is missing, and the drawer opens so you can watch.
After that:

| Command | What it does |
|---|---|
| `:Pep` | Open or close the drawer |
| `:Pep check` | See which plugins have updates |
| `:Pep update` | Review and apply them |

`specs = { import = 'plugins' }` is the default, so you can leave it out.

## The core

Everything in this section works with `addons = false`.

### What happens at startup

1. `setup()` reads your specs, from files or inline.
2. **Install.** Missing plugins wait until the UI is up, so you can see them arrive. What is already
   on disk starts right away.
3. **Your colorscheme** loads before every other plugin, if you named one.
4. **`init` hooks** run, and triggers are set up.
5. **`now` plugins** load, in order, dependencies first.
6. **`later` plugins** load once the UI is up, a few milliseconds at a time.
7. **Trigger plugins** load when their event, filetype, command or key comes.

`setup()` does not wait for installs or builds. Code in `init.lua` that needs a plugin belongs in
that plugin's `config`, or after `require('pep').load('name')`.

### Specs

A spec is a `vim.pack.Spec` with pep's fields beside it. A string is the shortest one.

```lua
return {
  'tpope/vim-sleuth',
  { 'stevearc/oil.nvim', opts = {}, load = 'now' },
  { src = 'https://codeberg.org/user/plugin.nvim', name = 'plugin', version = 'main' },
}
```

| Field | What it does |
|---|---|
| `[1]` or `src` | `owner/repo` for GitHub, or any URL git can clone |
| `name` | The plugin's name; default: the end of `src` |
| `version` | A branch, tag, commit, or `vim.version.range('1.*')`. `branch`, `tag` and `commit` work too |
| `deps` | Plugins to load first: names of other specs, or specs |
| `load` | When to load: see [below](#when-a-plugin-loads) |
| `event`, `ft`, `cmd`, `keys` | What triggers it |
| `init` | `function(p)`: runs at every startup, before the plugin loads |
| `opts` | A table for the plugin's `setup()`, or `function(p, opts)` that fills in or returns one |
| `main` | The module whose `setup()` gets `opts`, when pep cannot tell from the name |
| `config` | `function(p, opts)`: runs in place of `setup(opts)`. `true` calls `setup()` even without `opts`, `false` never calls it |
| `after` | `function(p)`: runs after the plugin is loaded and configured |
| `build` | What to run after an install or update: see [below](#builds) |
| `enabled` | `false`, or a function returning it: not installed, not loaded |
| `cond` | `false`, or a function returning it: installed, but not loaded this session |
| `dir` | A local folder to load from; `vim.pack` never touches it |
| `dev` | `true`: load from the `dev` folder in `setup()` |
| `module` | `false`: `require()` of its modules does not load it |
| `replay` | For a `later` plugin: also run its autocmds for files that are already open |

Several specs of one plugin become one: tables merge, triggers add up, and later values win.

### When a plugin loads

| `load` | When |
|---|---|
| `'now'` | During startup |
| `'later'` | Once the UI is up. The default without a trigger |
| `'trigger'` | On its `event`, `ft`, `cmd` or `keys`. The default with one |
| `'now_if_args'` | `now` if Neovim was started with a file, else `later` |
| `'later_if_args'` | `later` if Neovim was started with a file, else `now` |

```lua
return {
  { 'lewis6991/gitsigns.nvim', event = { 'BufReadPre', 'BufNewFile' }, opts = {} },
  { 'MeanderingProgrammer/render-markdown.nvim', ft = 'markdown', opts = {} },
  { 'folke/flash.nvim', keys = { { 's', function() require('flash').jump() end, mode = { 'n', 'x' } } } },
  { 'some/plugin', event = 'User MyEvent' }, -- an event with a pattern
}
```

What triggered the load then happens for real: the command runs with its arguments, the key is
fed again, and the plugin's own autocmds run for the event.

A `require()` of a waiting plugin's module loads that plugin too, so most load orders sort
themselves out. `setup({ module = false })` turns that off.

### Builds

```lua
return {
  { 'nvim-telescope/telescope-fzf-native.nvim', build = 'make' },       -- a shell command
  { 'nvim-treesitter/nvim-treesitter', build = ':TSUpdate' },           -- an Ex command
  { 'some/plugin', build = function(p) vim.print(p.path) end },         -- Lua, which may await
  { 'other/plugin', build = { 'npm ci', 'npm run build' } },            -- one after the other
}
```

A plugin waits for its build, and for those of its dependencies, before it loads. Two builds run at
once. A build cut short by quitting Neovim runs again at the next start.

### Commands

| Command | What it does | With `!` |
|---|---|---|
| `:Pep status` | Count plugins by state, and say what is on disk | |
| `:Pep check [name..]` | Fetch, and say which have updates. Moves nothing | |
| `:Pep update [name..]` | Update. Opens `vim.pack`'s review: `:write` applies, `:quit` does not | No review |
| `:Pep update pep` | Update pep itself, by this alias or by its name | Without asking |
| `:Pep restore [name..]` | Go back to the commits in the lockfile | Without asking |
| `:Pep sync` | Install what is missing, clean, then check | Without asking |
| `:Pep clean [name..]` | Delete plugins that no spec names: all, or these | Without asking |
| `:Pep del name..` | Delete these plugins | Without asking |
| `:Pep build [name..]` | Run builds again: these, or every plugin with one | |
| `:Pep load name..` | Load plugins now | |
| `:Pep get [name..]` | What `vim.pack` knows: branches, tags, where an update goes | |
| `:Pep log` | Open this session's log | |

The `!` goes after `Pep`: `:Pep! update`. Without add-ons, a bare `:Pep` is `:Pep status`.

### Checks and updates

Checks are part of the core, like installs and loads.

```lua
local pep = require('pep')

pep.check() -- every plugin
pep.check('gitsigns.nvim') -- one
pep.check({ 'flash.nvim', 'oil.nvim' }) -- several; a name there is no plugin for is reported
pep.updates() -- what checks found: { ['flash.nvim'] = { from = …, to = …, commits = 3 } }
```

A check fetches several plugins side by side and holds each one's repo while it does, so an update
of the same plugin waits its turn. An update clears what the check found.

### pep alone

```lua
require('pep').setup({ addons = false })
```

You keep installs, builds, loading, checks, updates, every command above and the whole core API.
pep speaks through `vim.notify`, `vim.pack` shows its own progress, and questions use Neovim's
`confirm()`.

## The add-ons

There are three, all on by default. Each is a single async task, and what it set up goes away when you
turn it off.

| Add-on | What it adds | Without it |
|---|---|---|
| [`ui`](#ui-the-drawer) | The drawer, `pep.open()`, `pep.close()`, `pep.toggle()` | `:Pep` prints a summary |
| [`messages`](#messages) | One quiet line of progress, a history, `:Pep messages`, `pep.messages()` | Plain `vim.notify`, and `vim.pack`'s own output |
| [`components`](#components) | `pep.components` for your statusline, and `pep.progress()` | Nothing in your statusline |

```lua
require('pep').setup({
  addons = {
    ui = { size = 75, numbers = true }, -- on, with options
    components = false, -- off
    messages = { level = vim.log.levels.WARN },
  },
})
```

Those you leave out keep their defaults. `require('pep').addon('ui', false)` turns one off while
Neovim runs, and `addon('ui')` turns it on again.

### ui: the drawer

A panel at the bottom of the screen that follows what pep does, as it does it. `:Pep` opens and closes
it, and it opens by itself while plugins install.

| View | What it shows |
|---|---|
| Plugins | Every plugin: its state, commit, what loads it, updates and full details |
| Triggers | Every event, filetype, command and key, and which plugins wait behind it |
| Profile | A timeline of startup and of every load after it |
| Logs | What pep and `vim.pack` said |

| Key | What it does |
|---|---|
| `<Tab>` `<S-Tab>` | Next view, previous view |
| `<CR>` | Open or close the details of what is under the cursor |
| `h` `l` | Show all plugins, or only those loaded, waiting, off, and so on |
| `<Space>` `a` `<Esc>` | Select one, select all, select none |
| `L` `u` `c` `i` `d` | Load, update, check, get info, delete: the selected plugins, or the one under the cursor |
| `U` `C` `I` | Update, check, get info: every plugin |
| `gf` | Go to the plugin's spec |
| `#` `=` `+` `q` | Number the rows, taller, shorter, close |

Options: `size` (50, 75 or 100 percent of the screen; default 50) and `numbers` (default `false`).
Its colors come from your colorscheme. The `Pep…` highlight groups are yours to set.

### messages

Decides what you see of what pep says. It gathers pep's reports and `vim.pack`'s output, shows long
work on one progress line, combines what came up during startup into one message, and keeps it all.

Options: `level` (the lowest level shown; default `INFO`), `progress` (default `true`) and `history`
(messages kept; default 1000).

### stats

`pep.stats()` is pep's own, and needs no add-on: every plugin's record keeps how long it took to load.

```lua
local s = require('pep').stats()
print(('%d plugins, started in %.0f ms'):format(s.count, s.startup_ms))
for _, l in ipairs(s.loads) do
  print(l.name, l.reason, l.ms)
end
```

Made for dashboards. `s.plugins` lists every plugin, loaded or not, with its `state`, `reason`, and
`ms`, `packadd` and `config` once it has loaded. `stats({ plugins = true })` adds each one's record,
and `stats({ pack = true })` what `vim.pack` has on disk.

### components

Three pieces of text for your statusline. Each is empty when it has nothing to say, and pep puts
none of them anywhere for you.

```lua
vim.o.statusline = ' %f %m%='
  .. "%{%v:lua.require'pep'.components.status()%} " -- installing 3/12
  .. "%{%v:lua.require'pep'.components.progress()%} " -- ███▏ 31%
  .. "%{%v:lua.require'pep'.components.updates()%} " -- ↑ 3
```

See [doc/examples/statusline.lua](doc/examples/statusline.lua) for lualine, heirline and
mini.statusline.

### Your own

An add-on is one async function. Give it a name of its own, or the name of one of pep's to take its
place:

```lua
require('pep').setup({
  addons = {
    loaded = function(me)
      -- Everything set up through `me` is undone when the add-on is turned off.
      local count = 0
      me.offer('loaded_count', function() -- require('pep').loaded_count()
        return count
      end)
      for _, data in me.events('Load') do
        count = count + 1
        vim.print(data.plugin.name .. ' loaded: ' .. data.reason)
      end
    end,
  },
})
```

| Call | What it does |
|---|---|
| `me.events(...)` | Read events in order, in a `for` loop |
| `me.offer(name, fn)` | Add `require('pep').name` |
| `me.command(name, def)` | Add `:Pep name`, or take over one of pep's |
| `me.answer(name, fn)` | Answer pep's questions (`Ask`) or show its reports (`Report`) your way |
| `me.task(name, fn)` | Run something beside the main loop |
| `me.defer(fn)` | Run your own cleanup |

A module name works as well: `addons = { loaded = 'my.loaded' }`.
[doc/examples/addon.lua](doc/examples/addon.lua) is a complete one to copy.

## Core and add-ons together

The core does the work in every row. The add-ons change what you see of it.

| What happens | Core alone | With the add-ons |
|---|---|---|
| **First start** | Asks, clones, builds and loads what is missing | The drawer opens and each row fills in; your statusline shows how far it is |
| **`:Pep check`** | Fetches and reports one line | Rows show each fetch, plugins with updates move to the top, the statusline shows `↑ 3` |
| **Opening the drawer** | – | Runs a check if the last one is over an hour old, else compares offline |
| **`:Pep update`** | Moves the plugins, runs builds, reports | Rows show each download and build, and `↑ 3` goes away |
| **A load fails** | Reports the error and goes on with the rest | The row turns red with the error in its details, and Logs keeps it |
| **A slow start** | `pep.base_stats()` has the total | Profile shows which plugin took the time, and `pep.stats()` gives it to your dashboard |

Here is one check, from start to end:

```text
:Pep check
   core      emits Checking ───────────▶ components: "checking 0/24"
   core      fetches plugins in parallel ▶ ui: a percent on each row
   core      emits Progress ───────────▶ messages: one progress line
   core      keeps pep.updates(), emits Checked
                                        ▶ ui: updates at the top · components: "↑ 3"
   core      reports "3 updates: …" ───▶ messages: shows it, or only keeps it
                                          while the drawer is open
```

The add-ons also work well together without knowing each other:

- While the drawer is open, nothing is printed beside it. `messages` keeps it all, and the Logs tab
  counts warnings you have not read.
- With `messages` off, the Logs view reads the session's log file instead.
- With `ui` off, `messages` and `components` still tell you what is going on.

Two setups in between:

```lua
-- Quiet: no drawer, only warnings, and the statusline tells you the rest
require('pep').setup({ addons = { ui = false, messages = { level = vim.log.levels.WARN } } })
```

```lua
-- Only the drawer
require('pep').setup({ addons = { messages = false, components = false } })
```

## Options

```lua
require('pep').setup({
  specs = { import = { 'plugins' } }, -- modules under lua/, folders, or specs
  addons = { ui = true, messages = true, components = true },
  colorscheme = nil, -- 'tokyonight': install, load and apply it before all else
  confirm = true, -- ask before installing, and review updates
  defer = true, -- wait for the UI before installing what is missing
  build_timeout = 300, -- seconds a build that calls done() may take
  module = true, -- require() of a plugin's module loads it
  dev = nil, -- '~/projects': where plugins with dev = true are
  disable_runtime = { 'gzip', 'tarPlugin' }, -- Neovim's own plugins to skip
  start_time = nil, -- vim.uv.hrtime() from the first line of your init.lua
  debug = false, -- log every step
})
```

### pep itself

pep is one of your plugins, as lazy.nvim is in lazy. It has a row, it counts in `stats()`, and
`check` and `update` take it with the rest; it follows its default branch. It was loaded by your
`init.lua`, so it shows as loaded at `start`, first of all, and its load time is how long `setup()`
took to read and register your specs, before any of them loads. `delete()` never deletes it, and
`enabled` and `cond` do not apply to it. To pin it, give it a spec, which merges into its own:

```lua
{ 'Techdeus88/pep.nvim', version = vim.version.range('1.*') }
```

Run from a checkout outside `vim.pack`'s folder, it is a `dir` plugin: shown, never updated.

## Lua API

| Function | What it does |
|---|---|
| `setup(opts)` | Start pep. Call it once |
| `add(specs)` | Add specs after `setup()` |
| `install(targets?)` | Install what is missing, every plugin or those named. A spec no plugin has yet is added first |
| `update(targets?, opts?)` | Update, with `vim.pack`'s review tab; `{ force = true }` applies without it. `'pep'` updates pep itself |
| `check(targets?, opts?)` | Look for updates, moving nothing |
| `updates()` | What checks found |
| `get(targets?, opts?)` | What `vim.pack` knows of plugins |
| `clean(targets?, opts?)` | Delete plugins no spec names any more: all of them, or those named. Asks unless `{ force = true }` |
| `delete(targets, opts?)` | Delete plugins from disk (`del` too). Asks unless `{ force = true }` |
| `sync(opts?)` | Install what is missing, then clean, then check |
| `build(targets?)` | Run builds again: those named, or every plugin with one |
| `load(name)` | Load a plugin now. Waits, and returns whether it loaded |
| `enable(name)` | Turn on a plugin that `cond` turned off, for this session; returns a task |
| `ready()` | A task that ends once your specs are read and `now` plugins have started |
| `plugin(name)`, `plugins()` | One plugin's record, or all of them. Read only |
| `now(fn)`, `later(fn)` | Run a function with the `now` or the `later` plugins. `now_if_args` and `later_if_args` too |
| `on(event, fn)` | Listen to an event; returns a function that stops it |
| `addon(name, value?)` | Turn an add-on on or off, or replace it |
| `stats(opts?)` | Startup time, plugin count, and every plugin with its load times |
| `base_stats()` | Startup time and plugin count only |
| `log(entries, opts?)` | Write a line, or a list of them, to this session's log (`:Pep log`); returns its path |

Every function from `install` to `build` returns a task, and takes the same *targets*: nothing (every
plugin), a name, an `owner/repo` or URL, a spec, a record from `plugin()`, or a list of any of these.

```lua
local pep = require('pep')
pep.update('gamma')                                   -- by name
pep.update({ 'nvim-lua/plenary.nvim', 'mini.nvim' })  -- a list, by src and by name
pep.install({ 'owner/new.nvim', event = 'BufRead' })  -- a new spec: added, then installed
pep.delete(pep.plugin('old.nvim'), { force = true })
pep.build('telescope-fzf-native.nvim')
pep.log({ 'formatted', { msg = 'slow', level = 'warn' } }, { scope = 'myconfig' })
```

Await a returned task in a task of your own:

```lua
vim.async.run(function()
  local result = vim.async.await(require('pep').check())
  vim.print(result.updates)
end)
```

## Events

```lua
require('pep').on('Load', function(d)
  vim.print(('%s loaded in %.1f ms'):format(d.plugin.name, d.ms.packadd + d.ms.config))
end)
```

The ones you are most likely to want are `Load`, `LoadError`, `Build`, `Installing` and `Installed`,
`Checking` and `Checked`, `Updating` and `Updated`, and `Done`. `:help pep-events` lists them all.

`Load`, `LoadError`, `Later` and `Done` are also `User` autocmds: `User pepLoad`, `User pepDone`.

## Coming from lazy.nvim

Most specs work as they are: `dependencies`, `lazy`, `branch`, `tag`, `commit`, `version = false`,
`event = 'VeryLazy'`, `import`, `keys`, `opts`, `config`, `init`, `build`, `cond` and `enabled` are
understood. What differs:

- **The plugin your functions get is pep's own record of it.** Its folder is `p.path`, not `p.dir`.
- **Plugins without a trigger load `later`**, once the UI is up, not during startup. Use
  `load = 'now'` or `lazy = false` for those you need at once.
- **There is no `priority`.** Name your `colorscheme` in `setup()`, and use `deps` for order.
- **Fields pep does not know** are ignored with a warning that names the spec.

## When something goes wrong

- `:Pep log` opens this session's log. The newest 20 are kept.
- `setup({ debug = true })` logs every step. `PEP_DEBUG=1 nvim` does so from before `setup()`.
- A plugin that failed to load says why, and is tried again with `:Pep load name`. One that failed to
  install is tried again with `:Pep sync`.
- A spec file with an error in it does not stop the others. `:Pep clean` deletes nothing until you
  mend it, because the plugins in it would look unused.

## Development

```sh
nvim -l tests/run.lua                 # every test, each in a Neovim of its own
nvim -l tests/run.lua check           # those with "check" in their name
luacheck lua plugin tests doc/examples
stylua --check lua plugin tests doc/examples
```
