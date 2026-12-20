# Copilot instructions for pep.nvim

## Validation commands

- Run the full integration suite with `nvim -l tests/run.lua`.
- Run one test case by passing its case-name substring, for example `nvim -l tests/run.lua loader` or `nvim -l tests/run.lua build_slots`.
- Run static analysis with `luacheck lua plugin tests examples`.
- Check formatting with `stylua --check lua plugin tests examples`.
- Format Lua with `stylua lua plugin tests examples` when formatting changes are intended.

The test runner must be invoked by Neovim, not standalone Lua: it creates local Git fixtures, launches a separate headless Neovim for each case, isolates XDG directories, and uses `PEP_ROOT`, `PEP_FIXTURES`, `PEP_HOME`, and `PEP_PHASE`. A case can declare `-- phases: N` to run repeatedly over the same isolated directories; `tests/helpers.lua` prints `pep: case done` only after the case assertions pass.

## Architecture

- `plugin/pep.lua` is the runtime entrypoint. It defines the `:Pep` command once and refuses to start unless the Neovim 0.13+ `vim.async` and `vim.pack` APIs exist.
- `lua/pep/init.lua` is the public API and startup coordinator. Setup collects and normalizes specs, registers plugin records, installs missing plugins, runs `init` hooks, arms triggers, loads `now` plugins, and queues `later` work for after the UI is usable. `add()` repeats the same registration/activation flow after setup.
- `spec.lua` converts user specs and imports into normalized `vim.pack` specs. PEP-specific fields live in `spec.data`; trigger fields (`event`, `ft`, `cmd`, `keys`, and registered custom fields) are interpreted by `handler.lua`. Dependencies are registered as plugin records and `graph.lua` computes dependency-first ranks and cuts one edge of declared cycles.
- `state.lua` is the authoritative plugin registry and enforces legal state transitions (`registered -> pending -> loading -> loaded` or `failed`, with disabled/ retry paths). Do not mutate plugin state directly; use `state.set()` and `state.activity()`.
- `disk.lua` is the only integration layer for `vim.pack` installs, updates, deletes, lockfile state, and pack events. `clone.lua` handles PEP’s pre-first-`vim.pack` local cloning path so deferred first-start installs can be asynchronous and cancellable.
- `updates.lua` is the core's update checks: `pep.check()`, `pep.updates()`, `:Pep check`, and the check that ends `:Pep sync`. Like install, build, load and update, it works with `addons = false`. A check is a top-level task whose fetches are its children, so closing it stops them; each fetch and comparison holds its repo's lock; every `Checking` is followed by a `Checked`, also when the check was closed or failed.
- `loader.lua` performs the load pipeline: wait for builds and dependencies, emit `LoadPre`, `packadd`, run `opts`/`config`/`after`, then mark the plugin loaded and emit `Load`. `build.lua` owns shell, Ex-command, and Lua builds; builds are plugin tasks and loads must wait for them.
- `handler.lua` groups lazy triggers by event/filetype/command/key and installs one shared stub or autocmd per trigger. Trigger firing loads all matching plugins in graph order, then replays the original event or mapping when appropriate. `modules.lua` adds the optional `require()` searcher that loads a pending plugin providing the requested module.
- `events.lua` is the internal extension boundary. Core modules emit named payload tables; add-ons and user code subscribe with `on()` or consume queued events with `stream()`. Answerable concerns (`Ask`, `Report`, `Said`) have one active responder and fall back to core behavior when unanswered.
- `addon.lua` keeps optional functionality isolated: the UI, messages, stats and statusline components. Installs, builds, loads, updates and update checks are core, not add-ons. An add-on is a long-lived async function receiving a `me` handle; registrations made through `me.defer`, `me.events`, `me.answer`, `me.offer`, `me.command`, and `me.task` are undone when the add-on stops or fails.

## Repository-specific conventions

- Keep core modules independent of optional add-ons. Core code may emit/answer events, but should not require a specific built-in add-on except through the configured default add-on list.
- Keep asynchronous work in `vim.async` tasks. Use `async.spawn`, `async.future`, `async.pawait`, and the repository’s wrappers rather than blocking the event loop; command handlers intentionally spawn work so `:Pep` returns promptly.
- Treat plugin records as shared state observed by events and UI add-ons. Preserve the state machine, emit the relevant event after state/activity changes, and use the existing `events.report()` path for user-visible errors.
- Preserve load ordering and idempotence: dependencies load first, concurrent requests share the plugin’s existing load task, and a plugin’s `plugin/`/`after/plugin/` files must not be sourced twice. Late loads also account for already-open buffers and filetype detection.
- Specs are copied before normalization. Support both native `vim.pack` fields and the compatibility aliases handled by `spec.lua`; add new PEP fields to its field registry rather than reading arbitrary top-level keys elsewhere.
- Builds may temporarily borrow plugin dependency paths and Lua modules. Cleanup must restore borrowed runtime paths and invalidate modules as `build.lua` does; shell builds run from the plugin directory and use a marker under `.git/pep-build` so interrupted builds rerun next start.
- Tests are black-box startup scenarios, not unit tests of individual helpers. Add or extend a `tests/cases/*.lua` case, use fixtures from `tests/run.lua` or create a local fixture there, and finish through the existing helper assertions/output protocol.
- Follow the checked-in Lua tooling: two-space indentation, Unix line endings, single-quote preference, and a 120-column limit (`.stylua.toml`, `.luacheckrc`). Use LuaLS annotations and the existing `pep.*` type aliases when extending public or cross-module data.
