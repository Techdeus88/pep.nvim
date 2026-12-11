-- When Neovim started, for the startup stat when your init.lua passes no `start_time`.
-- Neovim has no API for it, so pep asks the OS: sysctl on macOS, /proc on Linux,
-- GetProcessTimes on Windows. That is the real process start, earlier than anything
-- init.lua can take. Elsewhere, or if that fails, it falls back to the CPU time used
-- so far, which reads a few ms late.

local uv = vim.uv

local M = {}

---@return number ms since the epoch
local function wall_ms()
  local sec, usec = uv.gettimeofday()
  return sec * 1e3 + usec / 1e3
end

-- sizeof(struct kinfo_proc) on macOS: 648 bytes. Its first field is p_starttime, a timeval.
local KINFO_PROC_SIZE = 648

--- macOS: sysctl KERN_PROC_PID fills in one kinfo_proc. The offsets are read only when
--- the kernel wrote exactly the size they were checked against; any other size is a
--- layout this code does not know, so it falls back.
---@return number? ms since the process started
local function darwin()
  local ffi = require('ffi')
  pcall(
    ffi.cdef,
    [[
    int sysctl(int *name, unsigned int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen);
    int getpid(void);
  ]]
  )
  local mib = ffi.new('int[4]', { 1, 14, 1, ffi.C.getpid() }) -- CTL_KERN, KERN_PROC, KERN_PROC_PID
  local buf, len = ffi.new('uint8_t[?]', KINFO_PROC_SIZE), ffi.new('size_t[1]', KINFO_PROC_SIZE)
  if ffi.C.sysctl(mib, 4, buf, len, nil, 0) ~= 0 or len[0] ~= KINFO_PROC_SIZE then
    return
  end
  local sec = tonumber(ffi.cast('int64_t *', buf)[0])
  local usec = tonumber(ffi.cast('int32_t *', buf + 8)[0])
  return wall_ms() - (sec * 1e3 + usec / 1e3)
end

--- Windows: GetProcessTimes gives this process's creation time as a FILETIME,
--- 100 ns ticks since 1601-01-01 UTC.
---@return number? ms since the process started
local function windows()
  local ffi = require('ffi')
  pcall(
    ffi.cdef,
    [[
    typedef struct { uint32_t dwLowDateTime; uint32_t dwHighDateTime; } FILETIME;
    void *__stdcall GetCurrentProcess(void);
    int __stdcall GetProcessTimes(void *proc, FILETIME *created, FILETIME *exited, FILETIME *kernel, FILETIME *user);
  ]]
  )
  local k32 = ffi.load('kernel32')
  local created, exited = ffi.new('FILETIME'), ffi.new('FILETIME')
  local kernel, user = ffi.new('FILETIME'), ffi.new('FILETIME')
  if k32.GetProcessTimes(k32.GetCurrentProcess(), created, exited, kernel, user) == 0 then
    return
  end
  local ft = created --[[@as { dwHighDateTime: integer, dwLowDateTime: integer }]]
  local ms_since_1601 = (tonumber(ft.dwHighDateTime) * 4294967296 + tonumber(ft.dwLowDateTime)) / 1e4
  -- 1601-01-01 to 1970-01-01 is 11644473600 seconds.
  return wall_ms() - (ms_since_1601 - 11644473600000)
end

--- Linux: field 22 of /proc/self/stat is the start time in clock ticks after boot.
---@return number? ms since the process started
local function linux()
  local stat, up = io.open('/proc/self/stat'), io.open('/proc/uptime')
  local line, uptime = stat and stat:read('*l'), up and up:read('*n')
  if stat then
    stat:close()
  end
  if up then
    up:close()
  end
  -- The command name in parentheses may hold spaces; count fields after it.
  local rest = line and line:match('%) (.*)$')
  local ticks = rest and tonumber(vim.split(rest, ' ', { plain = true })[20])
  if not (ticks and uptime) then
    return
  end
  local ffi = require('ffi')
  pcall(ffi.cdef, 'long sysconf(int name);')
  local hz = tonumber(ffi.C.sysconf(2)) or 100 -- _SC_CLK_TCK
  return (uptime - ticks / hz) * 1e3
end

--- Milliseconds since this process started, by the OS, and where that came from.
---@param sysname? string default: this OS; for tests
---@return number ms
---@return 'os'|'cpu' source
function M.since_start(sysname)
  sysname = sysname or uv.os_uname().sysname
  local get = sysname == 'Darwin' and darwin
    or sysname == 'Linux' and linux
    or sysname == 'Windows_NT' and windows
    or nil
  local ok, ms = false, nil
  if get then
    ok, ms = pcall(get)
  end
  -- Linux's clocks tick every 10 ms, so a process this young can read 0 or just below it.
  -- More than a day is a misread, not a startup.
  if ok and type(ms) == 'number' and ms == ms and ms > -10 and ms < 864e5 then
    return math.max(ms, 0), 'os'
  end
  local ru = uv.getrusage()
  return ru and (ru.utime.sec + ru.stime.sec) * 1e3 + (ru.utime.usec + ru.stime.usec) / 1e3 or 0, 'cpu'
end

local start, source ---@type integer?, 'os'|'cpu'?

--- The process start as a `vim.uv.hrtime()` value, so it compares with one your init.lua
--- takes. Asked once: the OS answer does not change, and the CPU fallback only grows later.
---@return integer hrtime
---@return 'os'|'cpu' source
function M.process_start()
  if not start then
    local ms
    ms, source = M.since_start()
    start = uv.hrtime() - math.floor(ms * 1e6)
  end
  return start, source --[[@as 'os'|'cpu']]
end

return M
