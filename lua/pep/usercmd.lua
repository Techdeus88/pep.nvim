local M = {}

M.default = 'Pep'

local current

function M.text(sub)
  return ('`:%s%s`'):format(current or M.default, sub and (' ' .. sub) or '')
end

function M.check(name)
  if type(name) ~= 'string' or not name:find('^%u%w*$') then
    return false, 'a user command starts with a capital and has only letters and digits'
  end
  if name ~= current and vim.api.nvim_get_commands({})[name] then
    return false, 'that command already exists'
  end
  return true
end

function M.define(name)
  if name == current then
    return
  end
  if current then
    pcall(vim.api.nvim_del_user_command, current)
  end
  current = name
  vim.api.nvim_create_user_command(name, function(a)
    require('pep.command').run(a.fargs, a.bang)
  end, {
    nargs = '*',
    bang = true,
    desc = 'pep: plugins',
    complete = function(lead, line)
      return require('pep.command').complete(lead, line)
    end,
  })
end

function M.define_default()
  if not current then
    M.define(M.default)
  end
end

return M
