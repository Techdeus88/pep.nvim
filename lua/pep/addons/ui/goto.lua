-- Where a plugin's spec is written, for `gf` in the Plugins view. pep knows the file a spec
-- came from, not the line: that is looked up in the file's syntax tree, as it is now.

local spec = require('pep.spec')

local api = vim.api

local M = {}

-- How far a string is from being what names the plugin in its own spec: the least wins, and
-- of equals the first. Its source, or only its name, as where a function of yours makes the
-- source; not itself an item, a `src` or a `dir`; in the dependencies of another.
local by_name, loose, as_dep = 4, 1, 2

---@type table<string, true>
local names_it = { src = true, dir = true, name = true }

--- The name of the field a node is the value of: false for an item of a list, nil for neither.
---@param node TSNode
---@param text string
---@return string|false|nil
local function key(node, text)
  if node:type() ~= 'field' then
    return nil
  end
  local name = node:field('name')[1]
  return name and vim.treesitter.get_node_text(name, text) or false
end

--- Where in `text`, Lua, the spec of `p` is.
---@param p pep.Plugin
---@param text string
---@return integer? row, integer? col both from 0
function M.find(p, text)
  local ok, parser = pcall(vim.treesitter.get_string_parser, text, 'lua')
  if not ok then
    return
  end
  local best, row, col ---@type integer?, integer?, integer?
  local query = vim.treesitter.query.parse('lua', '(string content: (string_content) @text) @string')
  for id, node in query:iter_captures(parser:parse()[1]:root(), text) do
    if query.captures[id] == 'text' then
      local said = vim.treesitter.get_node_text(node, text)
      local s = spec.normalize(said)
      local far ---@type integer?
      if s and (s.src == p.src or p.dir and vim.fs.normalize(said) == p.dir) then
        far = 0
      elseif s and (said == p.name or spec.name(s) == p.name) then
        far = by_name
      end
      if far then
        local string = node:parent() --[[@as TSNode]]
        local up = string:parent()
        local of = up and key(up, text)
        if of == nil or of and not names_it[of] then
          far = far + loose
        end
        while up do
          local k = key(up, text)
          if k == 'deps' or k == 'dependencies' then
            far = far + as_dep
            break
          end
          up = up:parent()
        end
        if not best or far < best then
          best = far
          row, col = string:start()
        end
      end
    end
  end
  return row, col
end

--- Show the spec of `p`: in a window of this tabpage that has its file, or else this one.
---@param p pep.Plugin
---@param file string
function M.open(p, file)
  -- For <C-o>, also within one file.
  vim.cmd("normal! m'")
  local real = vim.uv.fs_realpath(file)
  local win = vim.iter(api.nvim_tabpage_list_wins(0)):find(function(w)
    local name = api.nvim_buf_get_name(api.nvim_win_get_buf(w))
    return real ~= nil and name ~= '' and vim.uv.fs_realpath(name) == real
  end)
  if win then
    api.nvim_set_current_win(win)
    vim.cmd("normal! m'")
  elseif vim.wo.winfixbuf or vim.bo.modified and not (vim.o.hidden or vim.o.autowriteall) then
    -- This window keeps what it shows.
    vim.cmd.split({ file, magic = { file = false } })
  else
    vim.cmd.edit({ file, magic = { file = false } })
  end
  local row, col = M.find(p, table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n'))
  if row then
    api.nvim_win_set_cursor(0, { row + 1, col })
    vim.cmd('normal! zvzz')
  end
end

return M
