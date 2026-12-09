-- "Suggest a move": in 1-player mode, on the human's turn, the built-in
-- engine's Hard search frames a legal move for the human's side, without
-- playing it. It is never offered when the game is over, against a second
-- human, or on the AI's turn, and a move, undo, redo or new game drops it,
-- even one still being worked out.
local DIR = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("chess suggest a move", function()
    local saved = {}
    local Screen, Board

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

    -- A screen on a fresh game. Deferred actions queue up in `pending`
    -- until run by hand, cancelScheduled drops them as ScreenBase does, and
    -- the AI's move is only recorded as asked for (`ai_asked`).
    local function newScreen(settings)
        settings = settings or {}
        local s = setmetatable({
            board = Board:new(),
            plugin = {
                getSetting  = function(_, k, d) local v = settings[k]; if v == nil then return d end; return v end,
                saveSetting = function(_, k, v) settings[k] = v end,
                saveState   = function() end,
            },
            board_widget = { refresh = function() end },
            pending = {},
            ai_asked = 0,
        }, { __index = Screen })
        s.schedule = function(self, _, fn) self.pending[#self.pending + 1] = fn end
        s.cancelScheduled = function(self) self.pending = {} end
        s.buildLayout = function(self)
            self.board_widget = { refresh = function() end, suggestion = self.suggestion }
        end
        s.updateStatus = function(self, msg)
            if not msg and self.suggestion then msg = "Suggested move highlighted" end
            self.status = msg
        end
        s.triggerAI = function(self) self.ai_asked = self.ai_asked + 1 end
        s.onGameEnd = function() end
        s.showMessage = function() end
        s.refreshActionBar = function() end
        return s
    end

    local function runPending(s)
        local list = s.pending
        s.pending = {}
        for _, fn in ipairs(list) do fn() end
    end

    local function isLegal(board, m)
        for _, l in ipairs(board:getLegalMoves()) do
            if l.fr == m.fr and l.fc == m.fc and l.tr == m.tr and l.tc == m.tc then return true end
        end
        return false
    end

    -- Plays the first legal move (for whichever side is to move).
    local function playAny(board)
        local m = board:getLegalMoves()[1]
        board:makeMove(m.fr, m.fc, m.tr, m.tc, m.special == "promo" and Board.W_QUEEN or nil)
    end

    it("frames a legal move for the human's side and does not play it", function()
        for _, color in ipairs({ "w", "b" }) do
            local s = newScreen({ player_color = color })
            if color == "b" then playAny(s.board) end   -- the AI (White) opens
            assert.equals(color, s.board.turn)
            local before = s.board:serialize()
            s:onSuggest()
            assert.equals("Thinking…", s.status)
            assert.is_nil(s.suggestion)
            runPending(s)
            local m = s.suggestion
            assert.is_table(m)
            assert.is_true(isLegal(s.board, m))
            assert.same(m, s.board_widget.suggestion)
            assert.same(before, s.board:serialize())
            assert.equals(color, s.board.turn)
            assert.equals("Suggested move highlighted", s.status)
        end
    end)

    it("gives the same answer for the same position", function()
        local s = newScreen()
        s:onSuggest(); runPending(s)
        local first = s.suggestion
        for _ = 1, 3 do
            s:onSuggest(); runPending(s)
            assert.same(first, s.suggestion)
        end
    end)

    it("is not offered when the game is over, against a human, or on the AI's turn", function()
        local s = newScreen({ players = 2 })
        assert.is_false(s:canSuggest())
        s:onSuggest()
        assert.equals(0, #s.pending)

        s = newScreen({ player_color = "b" })   -- White, the AI, to move
        assert.is_false(s:canSuggest())
        s:onSuggest()
        assert.equals(0, #s.pending)

        s = newScreen()
        s.board.status = "checkmate"
        assert.is_false(s:canSuggest())
        s = newScreen()
        s._time_forfeit = "w"
        assert.is_false(s:canSuggest())
    end)

    it("is dropped by a new game, even while being worked out", function()
        local s = newScreen()
        s:onSuggest()
        local stale = s.pending[1]
        s:onNewGame()
        assert.equals(0, #s.pending)
        stale()   -- an action that ran anyway must not mark the new game
        assert.is_nil(s.suggestion)

        s:onSuggest(); runPending(s)
        assert.is_table(s.suggestion)
        s:onNewGame()
        assert.is_nil(s.suggestion)
        assert.is_nil(s.board_widget.suggestion)
    end)

    it("is dropped by undo and redo, even while being worked out", function()
        local s = newScreen()
        playAny(s.board); playAny(s.board)    -- the human's move, the AI's reply
        s:onSuggest()
        local stale = s.pending[1]
        s:onUndo()
        assert.equals(0, #s.pending)
        stale()
        assert.is_nil(s.suggestion)

        s:onSuggest(); runPending(s)
        assert.is_table(s.suggestion)
        s:onRedo()
        assert.is_nil(s.suggestion)
        assert.is_nil(s.board_widget.suggestion)

        s:onUndo()
        s:onSuggest()
        stale = s.pending[1]
        s:onRedo()
        stale()
        assert.is_nil(s.suggestion)
    end)

    it("is cleared by the move played, and kept by selecting a piece", function()
        local s = newScreen()
        s:onSuggest(); runPending(s)
        local m = s.suggestion
        s:onCellTap(m.fr, m.fc)            -- selects the piece: not a move yet
        assert.same(m, s.suggestion)
        s:onCellTap(m.tr, m.tc)
        assert.is_nil(s.suggestion)
        assert.is_nil(s.board_widget.suggestion)
        assert.equals(1, s.ai_asked)
    end)
end)
