-- ---------------------------------------------------------------------------
-- uci_process.lua — minimal POSIX subprocess (fork/exec/pipe) via LuaJIT FFI,
-- used to talk to a UCI chess engine binary (e.g. Stockfish) over its
-- stdin/stdout.
--
-- POSIX-only by construction: fork()/execvp()/pipe()/poll() have no Windows
-- equivalent, and Android's /data partition is typically mounted `noexec` so
-- an external binary cannot run there regardless of this code. Every public
-- entry point is wrapped in pcall so a failure returns nil/false instead of
-- raising — callers must treat that as "engine unavailable", never crash.
-- ---------------------------------------------------------------------------

local M = {}

local ok_log, logger = pcall(require, "logger")
if not ok_log or type(logger) ~= "table" then logger = { warn = function() end } end

-- A line longer than this with no newline yet is dropped (an engine never
-- sends one; this only bounds memory if it sends garbage).
local MAX_CARRY = 65536

-- Pure helper (no FFI, so it is unit-tested): appends `chunk` to the partial
-- line kept in `carry.buf` and returns the complete lines, without their
-- "\n" or "\r\n". What follows the last newline stays in carry.buf for the
-- next read: a read stops at a byte count, not at a line end, so a line cut
-- at the boundary (a `bestmove` among them) must not be lost.
function M.splitLines(carry, chunk)
    local data = (carry.buf or "") .. (chunk or "")
    local lines = {}
    local pos = 1
    while true do
        local nl = data:find("\n", pos, true)
        if not nl then break end
        local line = data:sub(pos, nl - 1)
        if line:sub(-1) == "\r" then line = line:sub(1, -2) end
        lines[#lines + 1] = line
        pos = nl + 1
    end
    carry.buf = data:sub(pos)
    if #carry.buf > MAX_CARRY then carry.buf = "" end
    return lines
end

local function noFfi(why)
    function M.spawn() return nil, why end
    function M.pollLines() return 0 end
    function M.writeLine() end
    function M.closeFd() end
    function M.reap() return true end
    function M.kill() end
    return M
end

local ok_ffi, ffi = pcall(require, "ffi")
if not ok_ffi then return noFfi("ffi not available") end

local C = ffi.C

-- `pollfd_t` (not `struct pollfd`) so this never collides with a same-named
-- cdef already declared elsewhere in the shared LuaJIT FFI namespace.
local ok_cdef = pcall(ffi.cdef, [[
    typedef long ssize_t;
    typedef struct { int fd; short events; short revents; } pollfd_t;
    typedef void (*sighandler_t)(int);
    int pipe(int[2]);
    int fork(void);
    int execvp(const char *, char *const argv[]);
    void _exit(int);
    int waitpid(int, int *, int);
    int dup2(int, int);
    int close(int);
    ssize_t read(int, void *, size_t);
    ssize_t write(int, const void *, size_t);
    int poll(pollfd_t *fds, unsigned long nfds, int timeout);
    char *strerror(int);
    sighandler_t signal(int signum, sighandler_t handler);
]])

if not ok_cdef then return noFfi("ffi.cdef failed (not a POSIX platform?)") end

-- Separate, so a platform without it only loses the forced kill in stop.
-- (LuaJIT accepts an identical function redeclaration, e.g. if KOReader's
-- own ffi headers already declared it.)
local has_kill = pcall(ffi.cdef, [[ int kill(int pid, int sig); ]])

-- Writing to a pipe whose reader has already exited raises SIGPIPE, which by
-- default *terminates this whole process* (not a catchable Lua error, so
-- pcall alone cannot protect writeLine() below) — e.g. if the spawned engine
-- crashes and we still try to send it a command. Ignore it process-wide so a
-- dead engine just yields EPIPE from write() instead of killing KOReader.
local SIGPIPE = 13
pcall(function() C.signal(SIGPIPE, ffi.cast("sighandler_t", 1)) end)  -- 1 == SIG_IGN

local POLLIN  = 0x0001
local BUF_SZ  = 4096
local WNOHANG = 1   -- same value on Linux and macOS
-- At most this many reads per call: a search writes many `info` lines, and
-- one read per poll let the pipe fill up, which blocks the engine.
local MAX_READS = 16

local function errnoString()
    return ffi.string(C.strerror(ffi.errno()))
end

-- Spawns `cmd` with argv `args` (args[1] should be `cmd` itself), wiring its
-- stdin/stdout to two pipes. Returns pid, read_fd, write_fd on success, or
-- nil, error-message on failure. Never raises.
function M.spawn(cmd, args)
    local ok, a, b, c = pcall(function()
        local p2c = ffi.new("int[2]")
        if C.pipe(p2c) ~= 0 then error("pipe (stdin): " .. errnoString()) end
        local c2p = ffi.new("int[2]")
        if C.pipe(c2p) ~= 0 then
            C.close(p2c[0]); C.close(p2c[1])
            error("pipe (stdout): " .. errnoString())
        end

        local child_pid = C.fork()
        if child_pid < 0 then
            C.close(p2c[0]); C.close(p2c[1]); C.close(c2p[0]); C.close(c2p[1])
            error("fork: " .. errnoString())
        end

        if child_pid == 0 then
            -- Child: wire pipes to stdio, then exec. Never returns on success.
            C.close(p2c[1])
            C.dup2(p2c[0], 0); C.close(p2c[0])
            C.close(c2p[0])
            C.dup2(c2p[1], 1); C.dup2(c2p[1], 2); C.close(c2p[1])

            local argc = #args
            local argv = ffi.new("char*[?]", argc + 1)
            for i = 1, argc do argv[i - 1] = ffi.cast("char*", args[i]) end
            argv[argc] = nil
            C.execvp(cmd, argv)
            C._exit(127)  -- only reached if execvp itself failed
        end

        -- Parent: close the ends we don't use.
        C.close(p2c[0])
        C.close(c2p[1])
        return child_pid, c2p[0], p2c[1]
    end)
    if not ok then return nil, tostring(a) end
    return a, b, c
end

-- Non-blocking: call periodically (e.g. via UIManager:scheduleIn). Reads
-- what the engine has written so far (0 ms poll timeout) and calls
-- on_line(line) for every complete line. `carry` is a table owned by the
-- caller that keeps a partial line between calls (see splitLines).
-- Returns the number of lines, or "eof" when the engine closed its end
-- (it exited or crashed). Errors are logged, never raised.
function M.pollLines(fd, on_line, carry)
    carry = carry or {}
    local lines, eof = {}, false
    local ok, err = pcall(function()
        local pollfds = ffi.new("pollfd_t[1]")
        local buf
        for _ = 1, MAX_READS do
            pollfds[0].fd = fd
            pollfds[0].events = POLLIN
            pollfds[0].revents = 0
            if C.poll(pollfds, 1, 0) <= 0 or pollfds[0].revents == 0 then return end
            buf = buf or ffi.new("char[?]", BUF_SZ)
            local n = tonumber(C.read(fd, buf, BUF_SZ))
            if n == 0 then eof = true; return end
            if n < 0 then error("read: " .. errnoString()) end
            for _, line in ipairs(M.splitLines(carry, ffi.string(buf, n))) do
                lines[#lines + 1] = line
            end
        end
    end)
    if not ok then logger.warn("chess: UCI engine read failed:", err) end
    for _, line in ipairs(lines) do
        local ok_cb, cb_err = pcall(on_line, line)
        if not ok_cb then logger.warn("chess: UCI engine line handler failed:", cb_err) end
    end
    if eof then return "eof" end
    return #lines
end

-- Reaps the child `pid` without blocking (or blocking when `block` is set,
-- only after a kill). True once it is gone (reaped now, or not our child
-- any more), false while it still runs.
function M.reap(pid, block)
    if not pid then return true end
    local ok, r = pcall(function()
        return tonumber(C.waitpid(pid, nil, block and 0 or WNOHANG))
    end)
    if not ok then logger.warn("chess: waitpid failed:", r); return true end
    return r ~= 0
end

-- Sends signal `sig` (default SIGKILL, 9) to `pid`.
function M.kill(pid, sig)
    if not pid or not has_kill then return end
    local ok, err = pcall(function() C.kill(pid, sig or 9) end)
    if not ok then logger.warn("chess: kill failed:", err) end
end

function M.writeLine(fd, line)
    pcall(function()
        local data = line .. "\n"
        C.write(fd, data, #data)
    end)
end

function M.closeFd(fd)
    if fd then pcall(function() C.close(fd) end) end
end

return M
