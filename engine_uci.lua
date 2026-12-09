-- ---------------------------------------------------------------------------
-- engine_uci.lua — optional Stockfish/UCI backend, mirroring engine_home.lua's
-- interface: isAvailable(), requestMove(board, difficulty, callback), stop(),
-- onNewGame(), cancelPending().
--
-- Only usable where fork()/execvp()/pipe() work (uci_process.lua) and a
-- binary is present at PLUGIN_DIR/bin/stockfish. Never assumed available by
-- default — the screen only offers it once EngineUCI.binaryAvailable() is
-- true, and every failure (spawn, handshake timeout) degrades to "not ready"
-- rather than raising, so the home engine remains the safe fallback.
-- ---------------------------------------------------------------------------

local UIManager = require("ui/uimanager")
local ok_log, logger = pcall(require, "logger")
if not ok_log or type(logger) ~= "table" then logger = { warn = function() end } end

local _dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local function lrequire(name)
    local key = _dir .. name
    if not package.loaded[key] then
        package.loaded[key] = assert(loadfile(_dir .. name .. ".lua"))()
    end
    return package.loaded[key]
end
local UciProcess = lrequire("uci_process")
local PGN        = lrequire("pgn")

local HANDSHAKE_TIMEOUT_SEC = 3
local POLL_INTERVAL         = 0.1
-- A search gets its movetime plus this much before the watchdog gives up on
-- it (the reader is slow and the engine may answer a little late).
local WATCHDOG_GRACE_SEC    = 2
-- After this many timeouts in a row (no move answered in time between them)
-- the engine is taken as hung for good: it is stopped and marked failed, so
-- the screen plays the built-in engine from then on instead of waiting for
-- the watchdog on every move. Two, not one: a search cut by the reader
-- going to sleep, or one slow answer, should not drop Stockfish.
local MAX_TIMEOUTS          = 2
-- After "quit", how long the engine has to exit on its own before it is
-- killed (checked every REAP_INTERVAL).
local REAP_INTERVAL         = 0.2
local REAP_TRIES            = 5

local MOVETIME_MS = { easy = 500, medium = 1500, hard = 4000 }

local PROMO_LETTER_FROM_PTYPE = { [2] = "r", [3] = "n", [4] = "b", [5] = "q" }
local PTYPE_FROM_PROMO_LETTER = { q = 5, r = 2, b = 4, n = 3 }

local EngineUCI = {}
EngineUCI.__index = EngineUCI

function EngineUCI:new(binary_path)
    local o = setmetatable({}, self)
    o.binary_path = binary_path
    o.state = "unstarted"  -- unstarted | starting | ready | failed
    o.options = {}
    o.pending_callback = nil
    o._reader_running = false
    o._carry = { buf = "" }   -- partial line between two reads
    o._searches = 0           -- "go" sent whose "bestmove" has not come back yet
    o._request_id = 0         -- bumped per request / cancel: stale watchdogs do nothing
    o._timeouts = 0           -- watchdog timeouts in a row
    return o
end

-- Cheap static check (no spawn): does the binary exist and look executable?
function EngineUCI.binaryAvailable(binary_path)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok then return false end
    local mode = lfs.attributes(binary_path, "mode")
    if mode ~= "file" then return false end
    local perm = lfs.attributes(binary_path, "permissions")
    return type(perm) == "string" and perm:find("x") ~= nil
end

function EngineUCI:isAvailable()
    return self.state == "ready"
end

function EngineUCI:_send(line)
    if self.write_fd then UciProcess.writeLine(self.write_fd, line) end
end

-- Is there anything to read? Only during the handshake and while a search
-- (a current one, or a cancelled one whose bestmove is still to drain) is
-- running: an idle engine writes nothing, so nothing is polled between
-- moves (a 0.1 s timer for the whole game cost battery for nothing).
function EngineUCI:_needsPolling()
    return self.read_fd ~= nil and (self.state == "starting" or self._searches > 0)
end

function EngineUCI:_startPolling()
    if self._reader_running then return end
    self._reader_running = true
    local function poll()
        if not self:_needsPolling() then self._reader_running = false; return end
        local r = UciProcess.pollLines(self.read_fd, function(line) self:_onLine(line) end, self._carry)
        if r == "eof" then
            self._reader_running = false
            self:_onEngineGone()
            return
        end
        if not self:_needsPolling() then self._reader_running = false; return end
        UIManager:scheduleIn(POLL_INTERVAL, poll)
    end
    UIManager:scheduleIn(POLL_INTERVAL, poll)
end

-- The engine closed its output (it exited or crashed): a pending request
-- goes through the watchdog's fallback at once; the engine is marked failed
-- so the screen uses the built-in one from now on.
function EngineUCI:_onEngineGone()
    logger.warn("chess: UCI engine exited")
    local cb = self.pending_callback
    local was_starting = self.state == "starting"
    self:stop()
    self.state = "failed"
    if cb then cb(nil, "timeout") end
    if was_starting and self._on_ready then
        local ready = self._on_ready
        self._on_ready = nil
        ready(false)
    end
end

function EngineUCI:_onLine(line)
    line = line:match("^%s*(.-)%s*$")
    if line:find("^option") then
        local name = line:match("name%s+(.-)%s+type")
        if name then self.options[name] = true end
    elseif line == "uciok" then
        if self.state == "starting" then
            self.state = "ready"
            -- No .nnue network file is bundled, so classical eval only.
            self:_send("setoption name Use NNUE value false")
            local cb = self._on_ready
            self._on_ready = nil
            if cb then cb(true) end
        end
    elseif line:find("^bestmove") then
        -- Each "go" gets exactly one "bestmove", in order: while more than
        -- one is outstanding, this one answers an older, cancelled (or
        -- timed-out) search and must not reach the current request.
        if self._searches > 0 then self._searches = self._searches - 1 end
        if self._searches > 0 then return end
        local mv = line:match("^bestmove%s+(%S+)")
        local cb = self.pending_callback
        self.pending_callback = nil
        if cb then self._timeouts = 0 end
        self._request_id = self._request_id + 1   -- disarms the watchdog
        if cb then cb(mv) end
    end
end

-- Spawns + handshakes the engine. Calls on_ready(ok) exactly once, whether
-- that's success, spawn failure, or handshake timeout. A call while already
-- starting/ready just chains onto (or immediately satisfies) on_ready.
function EngineUCI:start(on_ready)
    if self.state == "ready" then
        if on_ready then on_ready(true) end
        return
    end
    if self.state == "starting" then
        local prev = self._on_ready
        self._on_ready = function(ok)
            if prev then prev(ok) end
            if on_ready then on_ready(ok) end
        end
        return
    end

    local pid, rfd, wfd = UciProcess.spawn(self.binary_path, { self.binary_path })
    if not pid then
        self.state = "failed"
        if on_ready then on_ready(false) end
        return
    end

    self.pid, self.read_fd, self.write_fd = pid, rfd, wfd
    self._carry = { buf = "" }
    self._searches = 0
    self._timeouts = 0
    self.state = "starting"
    self._on_ready = on_ready
    self:_startPolling()
    self:_send("uci")

    local deadline = os.time() + HANDSHAKE_TIMEOUT_SEC
    local function checkTimeout()
        if self.state ~= "starting" then return end
        if os.time() >= deadline then
            local cb = self._on_ready
            self._on_ready = nil
            self:stop()          -- closes fds; also resets state to "unstarted"
            self.state = "failed" -- ...then mark it distinctly failed (not just "never tried")
            if cb then cb(false) end
            return
        end
        UIManager:scheduleIn(POLL_INTERVAL, checkTimeout)
    end
    UIManager:scheduleIn(POLL_INTERVAL, checkTimeout)
end

function EngineUCI:stop()
    if self.write_fd then pcall(function() UciProcess.writeLine(self.write_fd, "quit") end) end
    UciProcess.closeFd(self.read_fd)
    UciProcess.closeFd(self.write_fd)
    local pid = self.pid
    self.pid, self.read_fd, self.write_fd = nil, nil, nil
    self.state = "unstarted"
    self.pending_callback = nil
    self._searches = 0
    self._carry = { buf = "" }
    self._request_id = self._request_id + 1
    self:_reap(pid)
end

-- Waits for the engine to exit after "quit" (and its stdin closed), without
-- blocking KOReader: checked now, then every REAP_INTERVAL; still running
-- after REAP_TRIES checks, it is killed. An exited child that is never
-- waited for stays a zombie until KOReader exits.
function EngineUCI:_reap(pid)
    if not pid then return end
    local tries = 0
    local function check()
        if UciProcess.reap(pid) then return end
        tries = tries + 1
        if tries > REAP_TRIES then
            logger.warn("chess: UCI engine did not quit, killing it")
            UciProcess.kill(pid, 9)
            UciProcess.reap(pid, true)
            return
        end
        UIManager:scheduleIn(REAP_INTERVAL, check)
    end
    check()
end

-- Cancels an in-flight requestMove (e.g. the user hit undo while the engine
-- was thinking) without killing the process itself. Its bestmove still
-- comes back (after "stop") and is dropped, since _searches counts it.
function EngineUCI:cancelPending()
    if self.pending_callback then
        self:_send("stop")
        self.pending_callback = nil
    end
    self._request_id = self._request_id + 1
end

function EngineUCI:onNewGame()
    if self.state == "ready" then self:_send("ucinewgame") end
end

function EngineUCI:_moveToUCI(move)
    local from = PGN.squareName(move.fr, move.fc)
    local to   = PGN.squareName(move.tr, move.tc)
    local promo = ""
    if move.special == "promo" then
        local pt = ((move.promo_piece - 1) % 6) + 1
        promo = PROMO_LETTER_FROM_PTYPE[pt] or "q"
    end
    return from .. to .. promo
end

function EngineUCI:_uciToMove(board, uci_move)
    if not uci_move or uci_move == "(none)" or #uci_move < 4 then return nil end
    local fr, fc = PGN.parseSquare(uci_move:sub(1, 2))
    local tr, tc = PGN.parseSquare(uci_move:sub(3, 4))
    if not fr or not tr then return nil end
    local promo_pt = #uci_move == 5 and PTYPE_FROM_PROMO_LETTER[uci_move:sub(5, 5)] or nil

    for _, m in ipairs(board:getLegalMoves()) do
        if m.fr == fr and m.fc == fc and m.tr == tr and m.tc == tc then
            if m.special == "promo" then
                if promo_pt and (((m.promo_piece - 1) % 6) + 1) == promo_pt then return m end
            else
                return m
            end
        end
    end
    return nil
end

-- difficulty: "easy" | "medium" | "hard". callback(move) gets the move (nil
-- if the engine has none), or callback(nil, "timeout") when the engine did
-- not answer in time or died: the caller then picks another engine (and,
-- once isAvailable() is false, keeps it). Uses
-- UCI_Elo if the engine advertises it (most modern Stockfish builds do),
-- else a fixed movetime.
function EngineUCI:requestMove(board, difficulty, callback)
    if self.state ~= "ready" then callback(nil); return end

    if self.options["UCI_Elo"] then
        local elo = ({ easy = 1200, medium = 1600, hard = 2000 })[difficulty] or 1600
        self:_send("setoption name UCI_LimitStrength value true")
        self:_send(("setoption name UCI_Elo value %d"):format(elo))
    end

    local uci_moves = {}
    for _, entry in ipairs(board._move_history) do
        uci_moves[#uci_moves + 1] = self:_moveToUCI(entry.move)
    end
    local position = "position startpos"
    if #uci_moves > 0 then position = position .. " moves " .. table.concat(uci_moves, " ") end
    self:_send(position)

    local movetime = MOVETIME_MS[difficulty] or MOVETIME_MS.medium
    self._request_id = self._request_id + 1
    local id = self._request_id
    self.pending_callback = function(uci_move, err)
        if err then callback(nil, err) return end
        callback(self:_uciToMove(board, uci_move))
    end
    self._searches = self._searches + 1
    self:_send(("go movetime %d"):format(movetime))
    self:_startPolling()

    -- Watchdog: no bestmove in time (engine stuck, line lost, reader too
    -- slow) -> the search is stopped and the callback gets (nil, "timeout"),
    -- so the screen plays this move with the built-in engine instead of
    -- waiting forever. A late bestmove is then dropped (_searches). After
    -- MAX_TIMEOUTS in a row the engine is stopped and marked failed
    -- (isAvailable() false) until it is started again.
    UIManager:scheduleIn(movetime / 1000 + WATCHDOG_GRACE_SEC, function()
        if self._request_id ~= id or not self.pending_callback then return end
        logger.warn("chess: UCI engine gave no bestmove in time")
        local cb = self.pending_callback
        self.pending_callback = nil
        self._request_id = self._request_id + 1
        self._timeouts = self._timeouts + 1
        if self._timeouts >= MAX_TIMEOUTS then
            logger.warn("chess: UCI engine not answering, stopping it")
            self:stop()
            self.state = "failed"
        else
            self:_send("stop")
        end
        cb(nil, "timeout")
    end)
end

return EngineUCI
