-- ---------------------------------------------------------------------------
-- EchecsScreen — game screen for the chess plugin
-- ---------------------------------------------------------------------------

local _dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local function lrequire(name)
    local key = _dir .. name
    if not package.loaded[key] then
        package.loaded[key] = assert(loadfile(_dir .. name .. ".lua"))()
    end
    return package.loaded[key]
end

local CenterContainer = require("ui/widget/container/centercontainer")
local Font            = require("ui/font")
local FrameContainer  = require("ui/widget/container/framecontainer")
local Geom            = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local Size            = require("ui/size")
local TextWidget      = require("ui/widget/textwidget")
local UIManager       = require("ui/uimanager")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")
local _               = require("i18n")
local T               = require("ffi/util").template

local MenuHelper       = require("menu_helper")
local ScreenBase       = require("screen_base")

local ChessBoard       = lrequire("board")
local EchecsBoardWidget = lrequire("board_widget")
local PGN              = lrequire("pgn")
local ChessClock       = lrequire("chess_clock")
local EngineHome       = lrequire("engine_home")
local EngineUCI        = lrequire("engine_uci")

local UCI_BINARY_PATH = _dir .. "bin/stockfish"


-- ---------------------------------------------------------------------------
-- EchecsScreen
-- ---------------------------------------------------------------------------

local GAME_RULES_EN = _([[
Chess — Rules

Standard chess between two players.

Pieces move as follows:
• King — one square in any direction; cannot move into check.
• Queen — any number of squares in any direction.
• Rook — any number of squares horizontally or vertically.
• Bishop — any number of squares diagonally.
• Knight — L-shape (2 squares then 1 square); the only piece that can jump over others.
• Pawn — moves forward one square (two on its first move); captures diagonally.

Special moves: castling, en passant, pawn promotion.
Win by delivering checkmate — putting the opponent's king in check with no escape.
]])

local GAME_RULES_FR = [[
Échecs — Règles

Partie d'échecs standard entre deux joueurs.

Chaque pièce se déplace ainsi :
• Roi — une case dans n'importe quelle direction ; ne peut pas se mettre en échec.
• Dame — autant de cases que souhaité dans n'importe quelle direction.
• Tour — autant de cases que souhaité horizontalement ou verticalement.
• Fou — autant de cases que souhaité en diagonale.
• Cavalier — en forme de "L" (2 cases puis 1 case) ; la seule pièce pouvant sauter.
• Pion — avance d'une case (deux lors du premier déplacement) ; capture en diagonale.

Coups spéciaux : roque, prise en passant, promotion du pion.
Gagnez en mettant le roi adverse en échec et mat.
]]

local EchecsScreen = ScreenBase:extend{}

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function EchecsScreen:init()
    local state = self.plugin:loadState()
    -- Backward compatible with old saves (the board data directly, no wrapper).
    local board_data = state and (state.board or (state.sq_flat and state)) or nil

    self.board = ChessBoard:new()
    if not self.board:load(board_data) then
        self.board:reset()
    end
    self._time_forfeit = state and state.time_forfeit or nil

    if self.plugin:getSetting("clock_enabled", false) then
        self:_createClock()
        if state and state.clock then self.clock:load(state.clock) end
        self.clock.turn = self.board.turn
    end

    -- Flip board when human plays black (so white is always at the bottom by default)
    local pc = self.plugin:getSetting("player_color", "w")
    self._flipped = (self.plugin:getSetting("players", 1) == 1 and pc == "b")
    ScreenBase.init(self)

    if self.board.status == "playing" and not self._time_forfeit then
        if self.clock then self.clock:start() end
        if self:_isAITurn() then self:triggerAI() end
    end
end

function EchecsScreen:serializeState()
    return {
        board        = self.board:serialize(),
        clock        = self.clock and self.clock:serialize() or nil,
        time_forfeit = self._time_forfeit,
    }
end

-- Checkmate, stalemate, a draw or a flag fall all end the game.
function EchecsScreen:isRoundOver()
    return self._time_forfeit ~= nil or self.board.status ~= "playing"
end

function EchecsScreen:_isAITurn()
    local players = self.plugin:getSetting("players", 1)
    if players ~= 1 then return false end
    local pc = self.plugin:getSetting("player_color", "w")
    -- AI plays the opposite color of the human
    local ai_color = (pc == "w") and "b" or "w"
    return self.board.turn == ai_color
end

-- ---------------------------------------------------------------------------
-- Layout
-- ---------------------------------------------------------------------------

function EchecsScreen:buildLayout()
    local is_landscape = self:isLandscape()

    -- Title bar with Options menu
    local title_bar = self:buildTitleBar(_("Chess"), function()
        local items = {
            { text = _("New game"), callback = function() self:onNewGame() end },
            { text = T(_("Difficulty: %1"), self:_diffLabel()),
              callback = function() self:openDifficultyMenu() end },
            { text = T(_("Players: %1"), self.plugin:getSetting("players", 1)),
              callback = function() self:openPlayersMenu() end },
            { text = T(_("Clock: %1"), self:_clockLabel()),
              callback = function() self:openClockMenu() end },
        }
        -- Only on the human's turn against the AI, right after "New game".
        if self:canSuggest() then
            table.insert(items, 2, { text = _("Suggest a move"), callback = function() self:onSuggest() end })
        end
        if EngineUCI.binaryAvailable(UCI_BINARY_PATH) then
            items[#items + 1] = { text = T(_("Engine: %1"), self:_engineLabel()),
                                  callback = function() self:openEngineMenu() end }
        end
        items[#items + 1] = { text = _("Export PGN"), callback = function() self:onExportPGN() end }
        items[#items + 1] = { text = _("Import PGN"), callback = function() self:onImportPGN() end }
        items[#items + 1] = self:makeRulesButtonConfig(GAME_RULES_EN, GAME_RULES_FR)
        return items
    end)

    local controls_w = self:getControlsWidth()
    self.status_text:setMaxWidth(controls_w)
    local controls = VerticalGroup:new{ align = "center", self.status_text }

    self.clock_text, self.clock_frame = nil, nil
    if self.clock then
        local face = Font:getFace("smallinfofont")
        self.clock_text = TextWidget:new{ text = "", face = face }
        self.clock_text:setMaxWidth(controls_w)
        -- The clock ticks every second and repaints only this frame
        -- (repaintPart). Its size is fixed, as wide as the widest time
        -- ("h:mm:ss" both sides), so a shorter text leaves no old pixels.
        local widest = TextWidget:new{ text = "00:00:00 ⤆ 00:00:00", face = face }
        local clock_size = widest:getSize()
        widest:free()
        self.clock_frame = FrameContainer:new{
            bordersize = 0, padding = 0, margin = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = math.min(controls_w, clock_size.w + Size.padding.default),
                                  h = clock_size.h },
                self.clock_text,
            },
        }
        controls[#controls + 1] = VerticalSpan:new{ width = Size.padding.small }
        controls[#controls + 1] = self.clock_frame
        self:_setClockText()
    end

    controls[#controls + 1] = VerticalSpan:new{ width = Size.span.vertical_large }
    controls[#controls + 1] = self:buildActionBar({
        { text = _("Undo"), callback = function() self:onUndo() end },
        { text = _("Redo"), callback = function() self:onRedo() end },
        { text = _("Flip"), callback = function() self:onFlipBoard() end },
    })

    local frame_pad = Size.padding.default
    local frame_extra = 2 * (frame_pad + Size.border.window)
    local budget_w, budget_h = self:getBoardBudget(title_bar, controls)
    self.board_widget = EchecsBoardWidget:new{
        board        = self.board,
        flipped      = self._flipped or false,
        suggestion   = self.suggestion,
        max_size     = math.min(budget_w, budget_h) - frame_extra,
        onCellAction = function(r, c) self:onCellTap(r, c) end,
    }

    local board_frame = FrameContainer:new{
        padding = frame_pad,
        margin  = 0,
        self.board_widget,
    }

    if is_landscape then
        local content = HorizontalGroup:new{
            align = "center",
            board_frame,
            HorizontalSpan:new{ width = self:getGutter() },
            controls,
        }
        self:buildLandscapeLayout(title_bar, content)
    else
        self:buildPortraitLayout(title_bar, board_frame,
            VerticalGroup:new{ align = "center", controls, VerticalSpan:new{ width = self:getGutter() } })
    end
    self:updateStatus()
end

function EchecsScreen:_diffLabel()
    local diff = self.plugin:getSetting("difficulty", "medium")
    return MenuHelper.DIFFICULTY_LABELS[diff] or diff
end

-- "10+0" (or "10+0 / 5+3" when the two sides differ), or "Disabled".
function EchecsScreen:_clockLabel()
    if not self.plugin:getSetting("clock_enabled", false) then return _("Disabled") end
    local base = self.plugin:getSetting("clock_base_minutes", { w = 10, b = 10 })
    local incr = self.plugin:getSetting("clock_increment_seconds", { w = 0, b = 0 })
    local w = string.format("%d+%d", base.w, incr.w)
    local b = string.format("%d+%d", base.b, incr.b)
    return w == b and w or (w .. " / " .. b)
end

local ENGINE_LABELS = {
    home = _("Home"),
    uci  = _("Stockfish (UCI)"),
}

-- The engine actually playing, which menus show. "uci" stays saved when
-- Stockfish stopped answering (it is the player's choice, and the hang may
-- not come back), and Stockfish is only started by choosing it in the menu:
-- on a screen just reopened, or after a hang, the built-in engine plays
-- (_getEngine), so the menu says so -- it used to say Stockfish meanwhile.
function EchecsScreen:_engineId()
    local id = self.plugin:getSetting("engine", "home")
    if id == "uci" and not (self._uci_engine and self._uci_engine:isAvailable()) then
        return "home"
    end
    return id
end

function EchecsScreen:_engineLabel()
    local id = self:_engineId()
    return ENGINE_LABELS[id] or id
end

-- ---------------------------------------------------------------------------
-- Cell tap handler
-- ---------------------------------------------------------------------------

function EchecsScreen:onCellTap(r, c)
    if self.board.status ~= "playing" then return end
    -- In 1-player mode, block taps when it's the AI's turn
    if self:_isAITurn() then return end

    local result = self.board:tapCell(r, c)
    if result == "move" or result == "promo_needed" then self:clearSuggestion() end

    if result == "promo_needed" then
        self:showPromoDialog()
        return
    end

    self.board_widget:refresh(self)
    self:updateStatus()

    if result == "move" then
        if self.clock then
            if self.board.status == "playing" then self.clock:switchPlayer() else self.clock:stop() end
        end
        self.plugin:saveState(self:serializeState())
        if self.board.status ~= "playing" then
            self:onGameEnd()
        elseif self:_isAITurn() then
            self:triggerAI()
        end
    end
end

-- ---------------------------------------------------------------------------
-- Promotion dialog
-- ---------------------------------------------------------------------------

function EchecsScreen:showPromoDialog()
    local board   = self.board
    local color   = board.promo_pending
        and (board.turn == "w" and "w" or "b")
        or  board.turn

    local W_QUEEN  = ChessBoard.W_QUEEN;  local B_QUEEN  = ChessBoard.B_QUEEN
    local W_ROOK   = ChessBoard.W_ROOK;   local B_ROOK   = ChessBoard.B_ROOK
    local W_BISHOP = ChessBoard.W_BISHOP; local B_BISHOP = ChessBoard.B_BISHOP
    local W_KNIGHT = ChessBoard.W_KNIGHT; local B_KNIGHT = ChessBoard.B_KNIGHT

    local pieces = (color == "w")
        and { W_QUEEN, W_ROOK, W_BISHOP, W_KNIGHT }
        or  { B_QUEEN, B_ROOK, B_BISHOP, B_KNIGHT }
    local labels = { _("Queen"), _("Rook"), _("Bishop"), _("Knight") }

    local buttons = {}
    for i, pv in ipairs(pieces) do
        local piece_val = pv
        local lbl       = labels[i]
        buttons[#buttons+1] = {
            text     = lbl,
            callback = function()
                UIManager:close(self._promo_dialog)
                self._promo_dialog = nil
                board:finishPromo(piece_val)
                self.board_widget:refresh(self)
                self:updateStatus()
                if self.clock then
                    if board.status == "playing" then self.clock:switchPlayer() else self.clock:stop() end
                end
                self.plugin:saveState(self:serializeState())
                if board.status ~= "playing" then
                    self:onGameEnd()
                elseif self:_isAITurn() then
                    self:triggerAI()
                end
            end,
        }
    end

    local ButtonDialog = require("ui/widget/buttondialog")
    self._promo_dialog = ButtonDialog:new{
        title   = _("Promotion — choose a piece:"),
        buttons = { buttons },
    }
    UIManager:show(self._promo_dialog)
end

-- ---------------------------------------------------------------------------
-- Game end handler
-- ---------------------------------------------------------------------------

local function drawReasonLabel(reason)
    if reason == "insufficient_material" then return _("insufficient material") end
    if reason == "repetition"            then return _("threefold repetition") end
    return _("50-move rule")
end

function EchecsScreen:onGameEnd()
    if self.clock then self.clock:stop() end

    local InfoMessage = require("ui/widget/infomessage")
    local msg
    if self._time_forfeit then
        local winner = (self._time_forfeit == "w") and _("Black") or _("White")
        msg = winner .. " " .. _("wins on time!")
    else
        local st = self.board.status
        if st == "checkmate" then
            local winner = (self.board.winner == "w") and _("White") or _("Black")
            msg = winner .. " " .. _("wins by checkmate!")
        elseif st == "stalemate" then
            msg = _("Stalemate — draw.")
        elseif st == "draw" then
            msg = _("Draw") .. " (" .. drawReasonLabel(self.board.draw_reason) .. ")."
        else
            return
        end
    end
    self:schedule(0.3, function()
        UIManager:show(InfoMessage:new{ text = msg, timeout = 5 })
    end)
end

-- ---------------------------------------------------------------------------
-- New game
-- ---------------------------------------------------------------------------

function EchecsScreen:onNewGame()
    self:cancelScheduled()            -- the old game's end message
    self:clearSuggestion()
    self:_cancelAI()  -- an AI move still pending belongs to the old game
    self.board:reset()
    self._time_forfeit = nil
    if self.clock then
        self.clock:reset()
        self.clock:start()
    end
    self.plugin:saveState(self:serializeState())
    self:buildLayout()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    -- If AI plays first
    if self:_isAITurn() then
        self:triggerAI()
    end
end

-- ---------------------------------------------------------------------------
-- Flip board
-- ---------------------------------------------------------------------------

function EchecsScreen:onFlipBoard()
    self._flipped = not (self._flipped or false)
    if self.board_widget then
        self.board_widget.flipped = self._flipped
        self.board_widget:refresh(self)
    end
end

-- ---------------------------------------------------------------------------
-- Undo
-- ---------------------------------------------------------------------------

function EchecsScreen:onUndo()
    self:_cancelAI()
    self:cancelScheduled()  -- a game-end message for the undone move
    self:clearSuggestion()
    -- Against the computer, undo back to a position where it is the human's
    -- move: usually the AI's reply and the human's move, only the human's
    -- move while the AI is still thinking (its search was just cancelled).
    if not self.board:undoMove() then return end
    while self:_isAITurn() and self.board:undoMove() do end
    self._time_forfeit = nil
    if self.clock then
        self.clock:syncTurn(self.board.turn)
        if self.board.status ~= "playing" then self.clock:stop() end
    end
    self.plugin:saveState(self:serializeState())
    self.board_widget:refresh(self)
    self:updateStatus()
    -- Undoing the AI's opening move (human playing Black) leaves it to move
    -- again; left alone, taps were ignored on the AI's turn and the board
    -- stayed dead until New game.
    if self:_isAITurn() then self:triggerAI() end
end

-- ---------------------------------------------------------------------------
-- Redo
-- ---------------------------------------------------------------------------

function EchecsScreen:onRedo()
    self:_cancelAI()
    self:cancelScheduled()  -- a suggestion still being worked out
    self:clearSuggestion()
    -- Symmetric to onUndo: against the computer, redo until it is the
    -- human's move again, or ask the AI for its move if none is left to redo.
    if not self.board:redoMove() then return end
    while self:_isAITurn() and self.board:redoMove() do end
    if self.clock then
        self.clock:syncTurn(self.board.turn)
        if self.board.status ~= "playing" then self.clock:stop() end
    end
    self.plugin:saveState(self:serializeState())
    self.board_widget:refresh(self)
    self:updateStatus()
    if self.board.status ~= "playing" then
        self:onGameEnd()
    elseif self:_isAITurn() then
        self:triggerAI()
    end
end

-- ---------------------------------------------------------------------------
-- AI trigger
-- ---------------------------------------------------------------------------

-- Returns the engine to use for AI moves: the UCI engine only if the user
-- selected it AND it is actually spawned+handshaked; the home engine always
-- works as the fallback (see openEngineMenu/_activateUCIEngine for how the
-- UCI engine gets activated in the first place).
function EchecsScreen:_getEngine()
    if self.plugin:getSetting("engine", "home") == "uci"
            and self._uci_engine and self._uci_engine:isAvailable() then
        return self._uci_engine
    end
    return self:_homeEngine()
end

-- The built-in engine, also the fallback when Stockfish does not answer.
function EchecsScreen:_homeEngine()
    if not self._home_engine then self._home_engine = EngineHome:new() end
    return self._home_engine
end

-- Cancels a pending AI move, whichever engine is computing it (after a
-- Stockfish timeout, the built-in engine is).
function EchecsScreen:_cancelAI()
    self:_getEngine():cancelPending()
    if self._home_engine then self._home_engine:cancelPending() end
end

function EchecsScreen:triggerAI()
    if self.board.status ~= "playing" then return end
    self:updateStatus(_("AI is thinking..."))
    local diff = self.plugin:getSetting("difficulty", "medium")
    local function onMove(move, err)
        -- Re-checked: "2 players", a new game or a flag fall may have come
        -- in the meantime, or the screen may have been closed.
        if self.board.status ~= "playing" or self._time_forfeit or not self:_isAITurn()
                or (UIManager.isWidgetShown and not UIManager:isWidgetShown(self)) then
            return
        end
        if err == "timeout" then
            -- Stockfish did not answer (stuck, crashed, or too slow on this
            -- reader): this move comes from the built-in engine. Once
            -- EngineUCI gave up on it (it died, or timed out twice in a
            -- row), so do the next ones, until Stockfish is chosen again.
            local uci = self._uci_engine
            if uci and not uci:isAvailable() then
                self:showMessage(_("Stockfish is not answering: the built-in engine plays from now on."))
            else
                self:showMessage(_("Stockfish did not answer, using the built-in engine."))
            end
            self:_homeEngine():requestMove(self.board, diff, onMove)
            return
        end
        if move then
            self.board:makeMove(move.fr, move.fc, move.tr, move.tc, move.promo_piece)
        end
        if self.clock then
            if self.board.status == "playing" then self.clock:switchPlayer() else self.clock:stop() end
        end
        if self.board_widget then self.board_widget:refresh(self) end
        self.plugin:saveState(self:serializeState())
        self:updateStatus()
        if self.board.status ~= "playing" then
            self:onGameEnd()
        end
    end
    self:_getEngine():requestMove(self.board, diff, onMove)
end

-- ---------------------------------------------------------------------------
-- Suggest a move (1-player mode, on the human's turn)
--
-- The built-in engine searches for the human's side at the Hard level, with
-- Hard's own depth and CPU budget, so a suggestion never takes longer than
-- the built-in Hard move. It does so even when Stockfish plays: Stockfish
-- answers asynchronously and may hang, and the built-in search keeps this
-- short and predictable. Of equally good moves it takes the first, so the
-- same position always gets the same answer. Deferred like the AI's move
-- (with a clock, the time counts on the human's side); the board widget
-- frames the two squares without playing the move, and the next move, undo,
-- redo, new game or players change clears it.
-- ---------------------------------------------------------------------------

function EchecsScreen:canSuggest()
    local board = self.board
    return self.plugin:getSetting("players", 1) == 1
        and board.status == "playing"
        and not self._time_forfeit
        and not board.promo_pending
        and not self:_isAITurn()
end

-- Drops the mark and any suggestion still being worked out.
function EchecsScreen:clearSuggestion()
    self._suggest_seq = (self._suggest_seq or 0) + 1
    self.suggestion = nil
    if self.board_widget then self.board_widget.suggestion = nil end
end

function EchecsScreen:onSuggest()
    if not self:canSuggest() then return end
    self:clearSuggestion()
    local seq = self._suggest_seq
    self:updateStatus(_("Thinking…"))
    self:schedule(0.05, function()
        if seq == self._suggest_seq then self:showSuggestion() end
    end)
end

function EchecsScreen:findSuggestion()
    local L = ChessBoard.AI_LEVELS.hard
    local m = self.board:getAIMove(L.depth, L.budget, { first = true })
    return m and { fr = m.fr, fc = m.fc, tr = m.tr, tc = m.tc }
end

function EchecsScreen:showSuggestion()
    local move = self:canSuggest() and self:findSuggestion()
    if move then
        self.suggestion = move
        self.board_widget.suggestion = move
    end
    self:updateStatus()
end

-- ---------------------------------------------------------------------------
-- Engine selection (home AI vs. optional Stockfish/UCI)
-- ---------------------------------------------------------------------------

function EchecsScreen:openEngineMenu()
    local current = self:_engineId()
    MenuHelper.openPickerMenu{
        title      = _("Engine"),
        items      = {
            { id = "home", text = ENGINE_LABELS.home },
            { id = "uci",  text = ENGINE_LABELS.uci },
        },
        current_id = current,
        on_select  = function(id)
            if id == "uci" then
                self:_activateUCIEngine()
            else
                if self._uci_engine then self._uci_engine:stop() end
                self.plugin:saveSetting("engine", "home")
            end
        end,
        parent = self,
    }
end

function EchecsScreen:_activateUCIEngine()
    if not self._uci_engine then
        self._uci_engine = EngineUCI:new(UCI_BINARY_PATH)
    end
    self:showMessage(_("Connecting to Stockfish engine…"))
    self._uci_engine:start(function(ok)
        if ok then
            self.plugin:saveSetting("engine", "uci")
            self:showMessage(_("Stockfish engine activated."))
        else
            self.plugin:saveSetting("engine", "home")
            self:showMessage(_("Failed to connect to Stockfish engine. Falling back to the home engine."))
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Screen close — stop the clock and terminate any spawned UCI engine so it
-- never keeps running in the background after the user leaves this screen.
-- ---------------------------------------------------------------------------

function EchecsScreen:closeScreen()
    if self.clock then self.clock:stop() end
    if self._uci_engine then self._uci_engine:stop() end
    if self._home_engine then self._home_engine:stop() end
    ScreenBase.closeScreen(self)
end

-- ---------------------------------------------------------------------------
-- Players menu
-- ---------------------------------------------------------------------------

function EchecsScreen:openPlayersMenu()
    local players = self.plugin:getSetting("players", 1)
    MenuHelper.openPickerMenu{
        title      = _("Players"),
        items      = {
            { id = 1, text = _("1 player (vs AI)") },
            { id = 2, text = _("2 players") },
        },
        current_id = players,
        on_select  = function(id)
            self:clearSuggestion()
            self.plugin:saveSetting("players", id)
            if id == 1 then
                self:openColorMenu()
            else
                self:updateStatus()
                UIManager:setDirty(self, function() return "ui", self.dimen end)
            end
        end,
        parent = self,
    }
end

function EchecsScreen:openColorMenu()
    local pc = self.plugin:getSetting("player_color", "w")
    MenuHelper.openPickerMenu{
        title      = _("Play as"),
        items      = {
            { id = "w", text = _("White") },
            { id = "b", text = _("Black") },
        },
        current_id = pc,
        on_select  = function(id)
            self:clearSuggestion()
            self.plugin:saveSetting("player_color", id)
            -- Auto-flip board: black player should see black at bottom
            self._flipped = (id == "b")
            self:updateStatus()
            UIManager:setDirty(self, function() return "ui", self.dimen end)
            if self:_isAITurn() and self.board.status == "playing" then
                self:triggerAI()
            end
        end,
        parent = self,
    }
end

-- ---------------------------------------------------------------------------
-- Difficulty menu
-- ---------------------------------------------------------------------------

function EchecsScreen:openDifficultyMenu()
    MenuHelper.openDifficultyMenu{
        current   = self.plugin:getSetting("difficulty", "medium"),
        on_select = function(id)
            self.plugin:saveSetting("difficulty", id)
            if self.diff_btn then
                local lbl = MenuHelper.DIFFICULTY_LABELS[id] or id
                self.diff_btn:setText(lbl, self.diff_btn.width)
            end
            self:updateStatus()
            UIManager:setDirty(self, function() return "ui", self.dimen end)
        end,
        parent = self,
    }
end

-- ---------------------------------------------------------------------------
-- Chess clock
-- ---------------------------------------------------------------------------

function EchecsScreen:_createClock()
    local base = self.plugin:getSetting("clock_base_minutes", { w = 10, b = 10 })
    local incr = self.plugin:getSetting("clock_increment_seconds", { w = 0, b = 0 })
    self.clock = ChessClock:new{
        base_minutes      = base,
        increment_seconds = incr,
        on_tick           = function() self:_onClockTick() end,
        on_timeout        = function(color) self:_onClockTimeout(color) end,
    }
end

function EchecsScreen:_setClockText()
    if not self.clock or not self.clock_text then return false end
    local w = self.clock:formatTime(self.clock:getRemainingTime("w"))
    local b = self.clock:formatTime(self.clock:getRemainingTime("b"))
    local marker = (self.clock.turn == "w") and " ⤆ " or " ⤇ "
    self.clock_text:setText(w .. marker .. b)
    return true
end

-- Every second: only the clock's frame is repainted and refreshed ("fast").
-- It used to repaint and refresh the whole screen (board and pieces) each
-- second. Moves, undo, game end keep their full refresh.
function EchecsScreen:_onClockTick()
    if not self:_setClockText() then return end
    if self.repaintPart then
        self:repaintPart(self.clock_frame)
    else   -- an older game-common (before ScreenBase:repaintPart)
        UIManager:setDirty(self, function() return "ui", self.dimen end)
    end
end

function EchecsScreen:_updateClockDisplay()
    if self:_setClockText() then
        UIManager:setDirty(self, function() return "ui", self.dimen end)
    end
end

function EchecsScreen:_onClockTimeout(color)
    if self.board.status ~= "playing" or self._time_forfeit then return end
    self._time_forfeit = color
    self:clearSuggestion()
    self:_updateClockDisplay()
    self.plugin:saveState(self:serializeState())
    self:updateStatus()
    self:onGameEnd()
end

function EchecsScreen:openClockMenu()
    local enabled = self.plugin:getSetting("clock_enabled", false)
    MenuHelper.openPickerMenu{
        title      = _("Clock"),
        items      = {
            { id = false, text = _("Disabled") },
            { id = true,  text = _("Enabled") },
        },
        current_id = enabled,
        on_select  = function(id)
            self.plugin:saveSetting("clock_enabled", id)
            if id then
                self:_promptClockTime("w")
            else
                if self.clock then self.clock:stop() end
                self.clock = nil
                self:buildLayout()
                UIManager:setDirty(self, function() return "ui", self.dimen end)
            end
        end,
        parent = self,
    }
end

function EchecsScreen:_promptClockTime(color)
    local InputDialog = require("ui/widget/inputdialog")
    local base = self.plugin:getSetting("clock_base_minutes", { w = 10, b = 10 })
    local incr = self.plugin:getSetting("clock_increment_seconds", { w = 0, b = 0 })
    local label = (color == "w")
        and _("White time (minutes + increment sec.)")
        or  _("Black time (minutes + increment sec.)")
    local default_text = string.format("%d + %d", base[color], incr[color])

    local dialog
    dialog = InputDialog:new{
        title = label,
        input = default_text,
        buttons = {{
            {
                text     = _("Cancel"),
                id       = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text             = _("OK"),
                is_enter_default = true,
                callback         = function()
                    local txt = dialog:getInputText()
                    local nb, ni = txt:match("^%s*(%d+)%s*%+%s*(%d+)%s*$")
                    if not nb then
                        self:showMessage(_("Invalid format. Use 'minutes + seconds'."))
                        return
                    end
                    base[color] = math.max(1, tonumber(nb))
                    incr[color] = math.max(0, tonumber(ni))
                    self.plugin:saveSetting("clock_base_minutes", base)
                    self.plugin:saveSetting("clock_increment_seconds", incr)
                    UIManager:close(dialog)
                    if color == "w" then
                        self:_promptClockTime("b")
                    else
                        self:_createClock()
                        if self.board.status == "playing" then self.clock:start() end
                        self:buildLayout()
                        UIManager:setDirty(self, function() return "ui", self.dimen end)
                    end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ---------------------------------------------------------------------------
-- Status bar
-- ---------------------------------------------------------------------------

function EchecsScreen:updateStatus(msg)
    -- Any move clears the suggestion first, so this lasts until the next one.
    if not msg and self.suggestion then msg = _("Suggested move highlighted") end
    local status
    if msg then
        status = msg
    elseif self._time_forfeit then
        local winner = (self._time_forfeit == "w") and _("Black") or _("White")
        status = winner .. " " .. _("wins on time!")
    else
        local board = self.board
        if board.status == "checkmate" then
            local winner = (board.winner == "w") and _("White") or _("Black")
            status = winner .. " " .. _("wins by checkmate!")
        elseif board.status == "stalemate" then
            status = _("Stalemate — draw.")
        elseif board.status == "draw" then
            status = _("Draw") .. " (" .. drawReasonLabel(board.draw_reason) .. ")."
        else
            local turn = (board.turn == "w") and _("White") or _("Black")
            local turn_part
            if board:isInCheck(board.turn) then
                turn_part = turn .. " — " .. _("CHECK!")
            else
                turn_part = T(_("%1 to move"), turn)
            end
            local diff_label
            if self.plugin:getSetting("players", 1) == 1 then
                local diff = self.plugin:getSetting("difficulty", "medium")
                diff_label = MenuHelper.DIFFICULTY_LABELS[diff] or diff
            end
            status = self:joinStatus(diff_label, turn_part)
        end
    end
    ScreenBase.updateStatus(self, status)
    -- Every move, undo, redo, AI reply, flag fall and import ends here.
    self:refreshActionBar()
end

-- ---------------------------------------------------------------------------
-- PGN export / import
-- ---------------------------------------------------------------------------

local function pgnResultTag(board)
    if board.status == "checkmate" then
        return (board.winner == "w") and "1-0" or "0-1"
    elseif board.status == "stalemate" or board.status == "draw" then
        return "1/2-1/2"
    end
    return "*"
end

function EchecsScreen:_pgnHeaders()
    local white_label, black_label = _("Player"), _("Player")
    if self.plugin:getSetting("players", 1) == 1 then
        local pc = self.plugin:getSetting("player_color", "w")
        if pc == "w" then black_label = _("AI") else white_label = _("AI") end
    end
    return {
        Event  = _("Chess Game"),
        Date   = os.date("%Y.%m.%d"),
        White  = white_label,
        Black  = black_label,
        Result = pgnResultTag(self.board),
    }
end

function EchecsScreen:onExportPGN()
    local PathChooser = require("ui/widget/pathchooser")
    local lfs = require("libs/libkoreader-lfs")
    UIManager:show(PathChooser:new{
        title             = _("Choose a folder for the PGN export"),
        path              = lfs.currentdir(),
        select_directory  = true,
        select_file       = false,
        show_parent       = self,
        onConfirm         = function(dir) self:_promptPGNFilename(dir) end,
    })
end

function EchecsScreen:_promptPGNFilename(dir)
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = _("PGN file name"),
        input = "partie.pgn",
        buttons = {{
            {
                text     = _("Cancel"),
                id       = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text             = _("Save"),
                is_enter_default = true,
                callback         = function()
                    local filename = dialog:getInputText():gsub("\n$", "")
                    if not filename:lower():match("%.pgn$") then
                        filename = filename .. ".pgn"
                    end
                    UIManager:close(dialog)
                    self:_writePGNFile(dir .. "/" .. filename)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function EchecsScreen:_writePGNFile(path)
    local sans = {}
    for _, entry in ipairs(self.board._move_history) do
        sans[#sans + 1] = entry.san
    end
    local pgn_text = PGN.buildPGN(self:_pgnHeaders(), sans)

    local fh, err = io.open(path, "w")
    if not fh then
        self:showMessage(_("PGN export failed: ") .. tostring(err))
        return
    end
    fh:write(pgn_text)
    fh:close()
    self:showMessage(_("Game exported to ") .. path)
end

function EchecsScreen:onImportPGN()
    local PathChooser = require("ui/widget/pathchooser")
    local lfs = require("libs/libkoreader-lfs")
    UIManager:show(PathChooser:new{
        title            = _("Choose a PGN file"),
        path             = lfs.currentdir(),
        select_directory = false,
        show_parent      = self,
        onConfirm        = function(path) self:_readPGNFile(path) end,
    })
end

function EchecsScreen:_readPGNFile(path)
    local fh, err = io.open(path, "r")
    if not fh then
        self:showMessage(_("Unable to open file: ") .. tostring(err))
        return
    end
    local text = fh:read("*a")
    fh:close()

    local headers, sans = PGN.parsePGN(text)
    local new_board = ChessBoard:new()
    for i, san in ipairs(sans) do
        if not new_board:makeMoveSAN(san) then
            self:showMessage(_("Invalid PGN move: ") .. san .. " (#" .. i .. ")")
            return
        end
    end

    self:clearSuggestion()
    self.board = new_board
    self._flipped = false
    self._time_forfeit = nil
    if self.clock then
        self.clock:reset()
        self.clock.turn = self.board.turn
        if self.board.status == "playing" then self.clock:start() end
    end
    self.plugin:saveState(self:serializeState())
    self:buildLayout()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    self:showMessage(_("Game imported (") .. #sans .. " " .. _("moves") .. ").")
end

return EchecsScreen
