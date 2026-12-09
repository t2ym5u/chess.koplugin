-- Screen side of the Stockfish watchdog and of the clock tick (audit
-- 2026-12-08, M1 and M3):
-- * when Stockfish does not answer, the built-in engine plays that move and
--   a message says so (the game used to wait forever);
-- * the clock's tick repaints its own frame only, not the whole screen
--   (board and pieces) every second.
local DIR = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("chess screen", function()
    local saved = {}
    local Screen, Board
    local dirty   -- arguments of UIManager:setDirty

    local function stub()
        return setmetatable({}, {
            __index = function(t, k) local s = stub(); rawset(t, k, s); return s end,
            __call  = function(_, a, b) if b ~= nil then return b end return a end,
        })
    end
    local function stubSearcher(name)
        return function() return stub() end, name
    end

    setup(function()
        saved.path = package.path
        package.path = DIR .. "?.lua;" .. package.path
        saved.loaded = {}
        for k, v in pairs(package.loaded) do saved.loaded[k] = v end
        for k in pairs(saved.loaded) do
            if type(k) == "string" and k:sub(1, #DIR) == DIR then package.loaded[k] = nil end
        end
        for _, name in ipairs({ "grid_widget_base", "screen_base", "menu_helper", "i18n" }) do
            package.loaded[name] = stub()
        end
        package.loaded["ui/uimanager"] = setmetatable({
            setDirty = function(_, w, f) dirty[#dirty + 1] = { w, f } end,
            isWidgetShown = function() return true end,
        }, { __index = function() return function() end end })
        package.loaded[DIR .. "board_widget"] = stub()
        local searchers = package.searchers or package.loaders
        searchers[#searchers + 1] = stubSearcher
        Screen = dofile(DIR .. "screen.lua")
        Board = package.loaded[DIR .. "board"]
    end)

    teardown(function()
        local searchers = package.searchers or package.loaders
        for i = #searchers, 1, -1 do
            if searchers[i] == stubSearcher then table.remove(searchers, i) end
        end
        for k in pairs(package.loaded) do
            if saved.loaded[k] == nil then package.loaded[k] = nil end
        end
        for k, v in pairs(saved.loaded) do package.loaded[k] = v end
        package.path = saved.path
    end)

    before_each(function() dirty = {} end)

    local function newScreen(settings)
        local s = setmetatable({
            board = Board:new(),
            plugin = {
                getSetting = function(_, k, d) local v = settings[k]; if v == nil then return d end; return v end,
                saveState = function() end,
            },
            board_widget = { refresh = function() end },
            messages = {},
            repainted = {},
        }, { __index = Screen })
        s.updateStatus = function() end
        s.onGameEnd = function() end
        s.showMessage = function(self, m) self.messages[#self.messages + 1] = m end
        s.repaintPart = function(self, w) self.repainted[#self.repainted + 1] = w end
        return s
    end

    it("plays the built-in engine's move when Stockfish times out", function()
        local s = newScreen({ players = 1, player_color = "b", engine = "uci" })
        s._uci_engine = {
            isAvailable = function() return true end,
            cancelPending = function() end,
            requestMove = function(_, _, _, cb) cb(nil, "timeout") end,
        }
        local home_asked = 0
        s._home_engine = {
            cancelPending = function() end,
            requestMove = function(_, board, _, cb)
                home_asked = home_asked + 1
                local m = board:getLegalMoves()[1]
                cb(m)
            end,
        }
        s:triggerAI()
        assert.are.equal(1, home_asked)
        assert.are.equal(1, #s.messages)
        assert.are.equal(1, #s.board._move_history)
        assert.are.equal("b", s.board.turn)
    end)

    -- Once EngineUCI gave up on Stockfish (hung for good, or gone), the
    -- built-in engine plays every later move at once, and says so once.
    it("keeps the built-in engine once Stockfish gave up", function()
        local s = newScreen({ players = 1, player_color = "b", engine = "uci" })
        local uci_asked = 0
        s._uci_engine = { state = "ready", cancelPending = function() end }
        function s._uci_engine:isAvailable() return self.state == "ready" end
        function s._uci_engine:requestMove(_, _, cb)
            uci_asked = uci_asked + 1
            self.state = "failed"
            cb(nil, "timeout")
        end
        local home_asked = 0
        s._home_engine = {
            cancelPending = function() end,
            requestMove = function(_, board, _, cb)
                home_asked = home_asked + 1
                cb(board:getLegalMoves()[1])
            end,
        }
        s:triggerAI()
        assert.are.same({ "Stockfish is not answering: the built-in engine plays from now on." }, s.messages)
        assert.are.equal(1, home_asked)
        -- The player moves; the computer's next move skips Stockfish.
        local m = s.board:getLegalMoves()[1]
        s.board:makeMove(m.fr, m.fc, m.tr, m.tc, m.promo_piece)
        s:triggerAI()
        assert.are.equal(1, uci_asked)
        assert.are.equal(2, home_asked)
        assert.are.equal(1, #s.messages)
        -- The saved choice stays Stockfish; the menu shows what plays.
        assert.are.equal("uci", s.plugin:getSetting("engine"))
        assert.are.equal("home", s:_engineId())
        s._uci_engine.state = "ready"
        assert.are.equal("uci", s:_engineId())
    end)

    -- Stockfish only starts when chosen in the menu: on a reopened screen the
    -- built-in engine plays, and the menu used to say "Stockfish" meanwhile.
    it("shows the built-in engine while Stockfish has not been started", function()
        local s = newScreen({ players = 1, player_color = "w", engine = "uci" })
        s._uci_engine = nil
        assert.are.equal("home", s:_engineId())
    end)

    it("cancels the built-in fallback too on Undo", function()
        local s = newScreen({ players = 1, player_color = "w", engine = "uci" })
        local cancelled = {}
        s._uci_engine = {
            isAvailable = function() return true end,
            cancelPending = function() cancelled.uci = true end,
        }
        s._home_engine = { cancelPending = function() cancelled.home = true end }
        s.cancelScheduled = function() end
        s:onUndo()
        assert.is_true(cancelled.uci)
        assert.is_true(cancelled.home)
    end)

    it("repaints only the clock's frame on each tick", function()
        local s = newScreen({ players = 2 })
        s.clock = {
            turn = "w",
            formatTime = function(_, t) return tostring(t) end,
            getRemainingTime = function(_, c) return c == "w" and 61 or 60 end,
        }
        local text
        s.clock_text = { setText = function(_, t) text = t end }
        s.clock_frame = {}
        s:_onClockTick()
        assert.are.equal("61 ⤆ 60", text)
        assert.are.same({ s.clock_frame }, s.repainted)
        assert.are.equal(0, #dirty)
    end)
end)
