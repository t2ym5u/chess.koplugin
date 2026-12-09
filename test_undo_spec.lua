-- Undo / Redo against the computer must always leave the game playable: it is
-- the human's move, or the AI has been asked for its move. Undoing the AI's
-- opening move (human playing Black) used to leave the AI to move with no
-- request sent, and taps are ignored on the AI's turn: the board was dead
-- until New game (2026-12-09).
local DIR = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("chess undo / redo against the computer", function()
    local saved = {}
    local Screen, Board

    -- Every KOReader / game-common module is a stub: any field is another
    -- stub, and calling one returns its last argument, so Class:extend{}
    -- returns its table and _("x") returns "x".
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
        -- Other specs leave real modules behind (the board widget and its
        -- game-common base): this one starts from stubs and a fresh board.
        for k in pairs(saved.loaded) do
            if type(k) == "string" and k:sub(1, #DIR) == DIR then
                package.loaded[k] = nil
            end
        end
        -- Stubbed up front: an earlier spec may have put common/ on
        -- package.path, where the real ones would be found first.
        for _, name in ipairs({ "grid_widget_base", "screen_base", "menu_helper", "i18n" }) do
            package.loaded[name] = stub()
        end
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

    -- A screen with the real board and rules; the engine, widgets and
    -- settings are stand-ins. `asked` counts the AI requests sent.
    local function newScreen(human_color, players)
        local settings = { players = players or 1, player_color = human_color }
        local s = setmetatable({
            board = Board:new(),
            plugin = {
                getSetting = function(_, k, d) local v = settings[k]; if v == nil then return d end; return v end,
                saveState = function() end,
            },
            board_widget = { refresh = function() end },
            asked = 0,
        }, { __index = Screen })
        s._getEngine = function() return { cancelPending = function() end } end
        s.cancelScheduled = function() end
        s.updateStatus = function() end
        s.onGameEnd = function() end
        s.triggerAI = function(self) self.asked = self.asked + 1 end
        return s
    end

    local function humanToMove(s) return not s:_isAITurn() end

    it("asks the AI again after undoing its opening move (human plays Black)", function()
        local s = newScreen("b")
        assert.is_true(s.board:makeMoveSAN("e4"))   -- the AI's opening
        s:onUndo()
        assert.are.equal(1, s.asked)
        assert.are.equal("w", s.board.turn)
    end)

    it("undoes the AI's reply and the human's move together", function()
        local s = newScreen("w")
        s.board:makeMoveSAN("e4"); s.board:makeMoveSAN("e5")
        s:onUndo()
        assert.is_true(humanToMove(s))
        assert.are.equal(0, #s.board._history)
        assert.are.equal(0, s.asked)
    end)

    it("undoes only the human's move while the AI is still thinking", function()
        local s = newScreen("w")
        s.board:makeMoveSAN("e4"); s.board:makeMoveSAN("e5"); s.board:makeMoveSAN("Nf3")
        s:onUndo()   -- AI was to reply to Nf3
        assert.is_true(humanToMove(s))
        assert.are.equal(2, #s.board._history)
        assert.are.equal(0, s.asked)
    end)

    it("does nothing when there is nothing to undo", function()
        local s = newScreen("w")
        s:onUndo()
        assert.are.equal(0, #s.board._history)
        assert.are.equal(0, s.asked)
    end)

    it("redoes back to the human's move", function()
        local s = newScreen("w")
        s.board:makeMoveSAN("e4"); s.board:makeMoveSAN("e5")
        s:onUndo()
        s:onRedo()
        assert.is_true(humanToMove(s))
        assert.are.equal(2, #s.board._history)
        assert.are.equal(0, s.asked)
    end)

    it("asks the AI when redo stops on its turn", function()
        local s = newScreen("w")
        s.board:makeMoveSAN("e4"); s.board:makeMoveSAN("e5"); s.board:makeMoveSAN("Nf3")
        s:onUndo()   -- undoes Nf3 only (AI had not replied)
        s:onRedo()   -- Nf3 again: the AI's reply was never played
        assert.are.equal(3, #s.board._history)
        assert.are.equal(1, s.asked)
    end)

    it("undoes one move at a time with two players", function()
        local s = newScreen("w", 2)
        s.board:makeMoveSAN("e4"); s.board:makeMoveSAN("e5")
        s:onUndo()
        assert.are.equal(1, #s.board._history)
        assert.are.equal(0, s.asked)
    end)
end)
