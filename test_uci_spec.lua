-- The optional Stockfish (UCI) engine must never leave the computer unable
-- to move (audit 2026-12-08, M1): a line cut at a read boundary was lost
-- (a split "bestmove" meant no move ever), the "bestmove" of a search
-- cancelled by Undo reached the next request, nothing gave up on a silent
-- engine, the process was never reaped, and the output was polled every
-- 0.1 s for the whole game. No real process here: uci_process is a fake
-- that feeds chunks through the real line splitter.
local DIR = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("UCI engine", function()
    local saved = {}
    local UciProcess   -- the real module (its FFI part is off under busted)
    local EngineUCI
    local fake         -- the fake process layer
    local tasks        -- scheduled { at = t, fn = fn }
    local now

    local function schedule(_, delay, fn)
        tasks[#tasks + 1] = { at = now + delay, fn = fn }
    end

    -- Runs every task due within `seconds`, in time order.
    local function advance(seconds)
        local stop_at = now + seconds
        while true do
            local best, bi
            for i, t in ipairs(tasks) do
                if t.at <= stop_at and (not best or t.at < best.at) then best, bi = t, i end
            end
            if not best then break end
            table.remove(tasks, bi)
            now = best.at
            best.fn()
        end
        now = stop_at
    end

    local function pollsPending() return #tasks end

    setup(function()
        saved.loaded = {}
        for k, v in pairs(package.loaded) do saved.loaded[k] = v end
        for k in pairs(saved.loaded) do
            if type(k) == "string" and k:sub(1, #DIR) == DIR then package.loaded[k] = nil end
        end
        package.loaded["ui/uimanager"] = { scheduleIn = schedule }
        package.loaded["logger"] = { warn = function() end }
        UciProcess = dofile(DIR .. "uci_process.lua")
        fake = {
            chunks = {}, written = {}, reaps_left = 0, killed = nil,
            spawn = function() return 42, 3, 4 end,
            writeLine = function(_, line) fake.written[#fake.written + 1] = line end,
            closeFd = function() end,
            pollLines = function(_, on_line, carry)
                carry = carry or {}   -- no carry: a partial line is lost
                -- One read per poll: each chunk ends at a read boundary.
                local n = 0
                local chunk = table.remove(fake.chunks, 1)
                for _, l in ipairs(UciProcess.splitLines(carry, chunk or "")) do
                    n = n + 1; on_line(l)
                end
                return n
            end,
            reap = function(_, block)
                if block then return true end
                if fake.reaps_left > 0 then fake.reaps_left = fake.reaps_left - 1; return false end
                return true
            end,
            kill = function(pid, sig) fake.killed = { pid, sig } end,
        }
        package.loaded[DIR .. "uci_process"] = fake
        EngineUCI = dofile(DIR .. "engine_uci.lua")
    end)

    teardown(function()
        for k in pairs(package.loaded) do
            if saved.loaded[k] == nil then package.loaded[k] = nil end
        end
        for k, v in pairs(saved.loaded) do package.loaded[k] = v end
    end)

    before_each(function()
        tasks, now = {}, 0
        fake.chunks, fake.written, fake.reaps_left, fake.killed = {}, {}, 0, nil
    end)

    -- A started, handshaken engine (the handshake's timers have run).
    local function readyEngine()
        local e = EngineUCI:new("/fake/stockfish")
        local ok
        e:start(function(r) ok = r end)
        fake.chunks = { "id name Fake\noption name UCI_Elo type spin\nuciok\n" }
        advance(0.5)
        assert.is_true(ok)
        return e
    end

    -- The board only needs a move history and the legal moves.
    local E2E4 = { fr = 7, fc = 5, tr = 5, tc = 5 }
    local D2D4 = { fr = 7, fc = 4, tr = 5, tc = 4 }
    local board = { _move_history = {}, getLegalMoves = function() return { E2E4, D2D4 } end }

    describe("line splitter", function()
        it("keeps a partial line for the next read", function()
            local carry = {}
            assert.are.same({ "info depth 1" }, UciProcess.splitLines(carry, "info depth 1\nbestm"))
            assert.are.same({ "bestmove e2e4 ponder e7e5" },
                UciProcess.splitLines(carry, "ove e2e4 ponder e7e5\n"))
            assert.are.equal("", carry.buf)
        end)

        it("strips a carriage return and keeps empty lines", function()
            assert.are.same({ "uciok", "" }, UciProcess.splitLines({}, "uciok\r\n\n"))
        end)

        it("returns nothing until a newline comes", function()
            local carry = {}
            assert.are.same({}, UciProcess.splitLines(carry, "best"))
            assert.are.same({}, UciProcess.splitLines(carry, "move"))
            assert.are.same({ "bestmove d2d4" }, UciProcess.splitLines(carry, " d2d4\n"))
        end)
    end)

    it("plays a bestmove split across two reads", function()
        local e = readyEngine()
        local got
        e:requestMove(board, "medium", function(m) got = m end)
        fake.chunks = { "info depth 9 pv e2e4\nbestmove e2", "e4\n" }
        advance(0.3)
        assert.are.equal(E2E4, got)
    end)

    it("drops the bestmove of a search cancelled by Undo", function()
        local e = readyEngine()
        local first, second = "unset", nil
        e:requestMove(board, "medium", function(m) first = m end)
        e:cancelPending()
        assert.are.equal("stop", fake.written[#fake.written])
        e:requestMove(board, "medium", function(m) second = m end)
        -- The cancelled search answers first, then the current one.
        fake.chunks = { "bestmove e2e4\n" }
        advance(0.3)
        assert.is_nil(second)
        fake.chunks = { "bestmove d2d4\n" }
        advance(0.3)
        assert.are.equal("unset", first)
        assert.are.equal(D2D4, second)
    end)

    it("gives up after movetime + 2 s with a timeout, and drops the late answer", function()
        local e = readyEngine()
        local calls = {}
        e:requestMove(board, "easy", function(m, err) calls[#calls + 1] = { m, err } end)
        advance(2.4)   -- easy: 0.5 s movetime + 2 s
        assert.are.equal(0, #calls)
        advance(0.2)
        assert.are.equal(1, #calls)
        assert.is_nil(calls[1][1])
        assert.are.equal("timeout", calls[1][2])
        assert.are.equal("stop", fake.written[#fake.written])
        -- The next request is not answered by the stuck search's bestmove.
        local next_move
        e:requestMove(board, "easy", function(m) next_move = m end)
        fake.chunks = { "bestmove e2e4\n" }
        advance(0.3)
        assert.is_nil(next_move)
        fake.chunks = { "bestmove d2d4\n" }
        advance(0.3)
        assert.are.equal(D2D4, next_move)
        assert.are.equal(1, #calls)
    end)

    it("does not fire the watchdog once the move came", function()
        local e = readyEngine()
        local calls = 0
        e:requestMove(board, "easy", function() calls = calls + 1 end)
        fake.chunks = { "bestmove e2e4\n" }
        advance(10)
        assert.are.equal(1, calls)
    end)

    it("falls back at once when the engine exits", function()
        local e = readyEngine()
        local err
        e:requestMove(board, "medium", function(_, x) err = x end)
        fake.pollLines = (function(orig)
            return function() fake.pollLines = orig; return "eof" end
        end)(fake.pollLines)
        advance(0.2)
        assert.are.equal("timeout", err)
        assert.is_false(e:isAvailable())
    end)

    it("polls only while a search is running", function()
        local e = readyEngine()
        assert.are.equal(0, pollsPending())
        e:requestMove(board, "medium", function() end)
        fake.chunks = { "bestmove e2e4\n" }
        advance(0.2)
        -- Only the (disarmed) watchdog is left: no poll is rescheduled.
        advance(5)
        assert.are.equal(0, pollsPending())
    end)

    it("reaps the process on stop, and kills it if it does not quit", function()
        local e = readyEngine()
        fake.reaps_left = 0
        e:stop()
        assert.is_nil(fake.killed)
        assert.are.equal("quit", fake.written[#fake.written])

        e = readyEngine()
        fake.reaps_left = 100   -- never exits on its own
        e:stop()
        advance(5)
        assert.are.same({ 42, 9 }, fake.killed)
        assert.are.equal(0, pollsPending())
    end)

    -- A Stockfish hung for good made every later move wait for the watchdog
    -- (movetime + 2 s) again before the built-in engine played it.
    describe("an engine that stops answering", function()
        local function timeout(e)
            local err
            e:requestMove(board, "easy", function(_, x) err = x end)
            advance(2.6)
            assert.are.equal("timeout", err)
        end

        it("is stopped after two timeouts in a row", function()
            local e = readyEngine()
            timeout(e)
            assert.is_true(e:isAvailable())
            timeout(e)
            assert.is_false(e:isAvailable())
            assert.are.equal("failed", e.state)
            assert.are.equal("quit", fake.written[#fake.written])
            -- Nothing is left to wait for: no poll, no watchdog.
            advance(10)
            assert.are.equal(0, pollsPending())
        end)

        it("is kept when a move comes in time between two timeouts", function()
            local e = readyEngine()
            timeout(e)
            local got
            e:requestMove(board, "easy", function(m) got = m end)
            fake.chunks = { "bestmove e2e4\n" }   -- the late answer of the timed-out search
            advance(0.15)
            fake.chunks = { "bestmove d2d4\n" }
            advance(0.3)
            assert.are.equal(D2D4, got)
            timeout(e)
            assert.is_true(e:isAvailable())
        end)

        it("a late answer does not count as one in time", function()
            local e = readyEngine()
            timeout(e)
            fake.chunks = { "bestmove e2e4\n" }  -- late: the request is already gone
            timeout(e)
            assert.is_false(e:isAvailable())
        end)

        it("starts again when Stockfish is chosen again", function()
            local e = readyEngine()
            timeout(e)
            timeout(e)
            local ok
            e:start(function(r) ok = r end)
            fake.chunks = { "uciok\n" }
            advance(0.5)
            assert.is_true(ok)
            assert.is_true(e:isAvailable())
            timeout(e)
            assert.is_true(e:isAvailable())   -- the count starts over
        end)
    end)
end)
