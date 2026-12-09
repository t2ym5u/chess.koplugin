# Changelog

All notable changes to this project will be documented in this file.

## [1.5.2] - 2026-12-09

### Changed
- Picks up game-common 1.26.0: sub-second timers, board-zoom drags
  that add up.
- Thick grid lines (Display setting): the interior grid lines are drawn in
  a darker grey, so they show on the dark squares too (they had the dark
  squares' own grey). Thin grid lines draw exactly as before.

## [1.5.1] - 2026-12-09

### Changed
- Picks up game-common 1.25.0: board zoom with clue bands on every side,
  board refreshes through the screen.
- Thick grid lines from the shared Display setting (title-bar menu →
  Display) now reach the board's grid lines and border. Thin grid lines draw
  exactly as before.

## [1.5.0] - 2026-12-09

### Added
- "Suggest a move" in the menu, against the computer on your turn: the
  built-in engine looks for your best move at the Hard level (no longer than
  its own Hard move, even when Stockfish plays) and frames its two squares
  on the board without playing it. With the clock on, the time counts on
  yours. The next move, undo, redo or new game clears it.

### Fixed
- The Engine menu said "Stockfish" on a reopened game while the built-in
  engine was playing (Stockfish only starts when chosen in the menu): it now
  shows the engine actually playing.
- When Stockfish stops answering for good, the computer no longer waits for
  it on every move: after two moves in a row with no answer in time (or at
  once if it exits), Stockfish is stopped and the built-in engine plays the
  rest of the session, with a message saying so. Choosing Stockfish again
  in the menu restarts it; the saved engine choice is kept.

### Changed
- Picks up game-common 1.24.0: the shared Display setting (larger text,
  thicker grid lines, landscape controls on the left), Records and Daily
  Challenge solves, board zoom where cells are small.


## [1.4.9] - 2026-12-09

### Fixed
- With the optional Stockfish engine, the computer could stop moving for
  good: an answer cut in two by a read was lost, and the answer to a
  search cancelled by Undo could be taken for the next move. Answers are
  now read whole and stale ones are dropped.
- When Stockfish does not answer in time (its thinking time plus 2 s) or
  stops, the built-in engine plays that move and a short message says so,
  instead of the game waiting forever.
- Closing the game or switching back to the built-in engine now ends the
  Stockfish process properly (it was left behind as a defunct process).

### Changed
- Picks up game-common 1.23.0: timers and play time stop while the reader
  sleeps, and a saved game that can no longer be read offers to start a new
  one instead of keeping the game from opening.
- The chess clock refreshes only its own line every second, without
  flashing, instead of redrawing the whole screen (board and pieces) each
  second.
- With Stockfish, the game no longer checks for the engine's output every
  0.1 s for the whole game, only while the engine is thinking.

## [1.4.8] - 2026-12-09

### Fixed
- Undo against the computer could leave the board dead: playing Black,
  undoing the computer's first move left it to move with nothing asking it
  to, and taps were ignored until New game. Undo now always ends on your
  move, or asks the computer for its move; the same goes for Redo. Undo
  while the computer is thinking takes back only your own move.

### Changed
- Picks up game-common 1.22.1: the category table knows the games released
  on 2026-11-30.

## [1.4.7] - 2026-11-30

### Changed
- Picks up game-common 1.22.0: grid topology and hexagon drawing for the new
  board variants, and the Daily Challenge's board of the day. No change to
  this game.

## [1.4.6] - 2026-11-24

### Fixed
- After "New game" the computer's pending move from the old game could land
  on the new board, and the built-in engine kept thinking after the game was
  closed.
- Picks up game-common 1.20.0: a deferred action (timer tick, computer's
  move, card flip) no longer runs once the game is closed or a new game has
  started, and the game is saved a few seconds after a move instead of after
  every one, and at once on close, suspend or power-off.

## [1.4.5] - 2026-11-24

### Changed
- Picks up game-common 1.19.0: with the Dashboard installed, the title bar's
  close icon becomes a house that goes back to it.

## [1.4.4] - 2026-11-24

### Changed
- Picks up game-common 1.18.0: a status line cut off with "…" opens in full
  when tapped, so a long hint can be read.

## [1.4.3] - 2026-11-18

### Changed
- Picks up game-common 1.17.0, which now redraws the board through the
  game screen (the fix of 1.4.2 moves there; nothing changes on screen).

## [1.4.2] - 2026-11-18

### Fixed
- Flip turns the board on screen at once.

## [1.4.1] - 2026-11-12

### Changed
- Picks up game-common 1.16.0: games for two readers (new Two readers
  category) and the shared Start / Join dialog.

## [1.4.0] - 2026-11-05

### Changed
- Easy now plays like a casual player: it picks at random among moves that
  are nearly as good as its best, and sometimes slips and drops a piece.
  It still plays a checkmate it sees. Before, it never lost to a beginner.
- Hard looks four moves ahead instead of three (within 2.5 s on an
  e-reader), so the three levels are further apart.

### Fixed
- The AI converts won games instead of drawing them: it now sees a
  stalemate or a checkmate at the end of its search, counts a position
  that has already occurred as a draw, drives a lone king to the edge with
  its own king, and prefers captures and pawn moves when the fifty-move
  rule gets close. Easy used to stalemate or repeat moves in about a third
  of its games while several pawns up.

## [1.3.2] - 2026-11-04

### Fixed
- A game no longer crashes when an outdated plugin is installed alongside:
  shared modules left behind by an older plugin are replaced by this
  plugin's own copy instead of being used as they are.

## [1.3.1] - 2026-11-04

### Changed
- Uses less memory: the game loads when you open it, not when KOReader
  starts, so it no longer takes memory or startup time while unplayed.

## [1.3.0] - 2026-11-04

### Changed
- The built-in AI is several times faster: Hard's slowest move went from
  about 1.6 s to 0.14 s on a desktop (on a Kobo, from roughly 40 s to at
  most 2.5 s), and every level now has a time limit (Hard 2.5 s, Medium 1.5 s, Easy 0.5 s on
  an e-reader). When a move would take longer, the AI deepens its search one
  step at a time and plays the best move of the deepest search it finished;
  on a Kobo, Hard still completes its full search on about 98 % of moves.

### Fixed
- The AI misread the value of every piece (the material table was shifted
  by one: white pawns counted for nothing and black pawns for more than a
  queen), so it played far below its level. It now wins about 18 games out
  of 20 against the previous version at the same level.
- Pawn checks were not detected: a king could step onto a square attacked
  by a pawn, and a pawn giving check was ignored.
- When several moves lead to mate, the AI now picks the quickest one
  instead of possibly delaying it forever.

## [1.2.3] - 2026-11-03

### Changed
- Picks up game-common 1.11.0: the shared on-screen keyboard (where used)
  gives every key the same letter size, and the no-repeat history helper.

## [1.2.2] - 2026-11-02

### Changed
- Picks up game-common 1.10.0: the shared Tools → Games menu also lists
  the games' new "· multiplayer" entries under Party & quiz.

## [1.2.1] - 2026-11-02

### Changed
- Listed under **Tools → Games**, grouped by category, instead of its own
  entry in the Tools menu (game-common 1.9.1).

## [1.2.0] - 2026-10-30

### Changed
- Redesigned play screen: the board fills the room the controls leave, with a
  full-width Undo/Redo/Flip bar.
- Title-bar menu in the shared order, with current values: New game (was
  "New"), "Difficulty: Medium", "Players: 1", "Clock: 10+0" (or "Disabled"),
  "Engine: Home" when a UCI engine is installed, then Export/Import PGN and
  Rules. Players, Clock and Engine used to show no value.
- The status line reads "Medium · White to move" (the "(AI=Black)" part is
  gone) and wraps in landscape instead of being cut off.
- Once the game is over (checkmate, stalemate, draw or flag fall), the action
  bar shows "New game" in place of Undo/Redo/Flip.

### Fixed
- The rank and file labels around the board, and the letters used for pieces
  on very small squares, were scaled by DPI twice and came out too large on
  high-DPI screens; they are now sized in pixels and centred.

## [1.1.21] - 2026-10-01

### Fixed
- Picks up game-common v1.5.0. Play statistics were recorded under a key no
  tool could match: `ReaderUI`/`FileManager:registerModule()` rewrite a plugin
  instance's `name` to `reader<id>` / `filemanager<id>` right after it is
  built, so this game's sessions were split across two rows and neither
  carried its plugin id. Rows written under the old keys are merged back on
  first read. The same release brings the `stopPlugin()` /
  `deletePluginSettings()` hooks KOReader 2026.07 calls when a plugin is
  deleted from the device (PR #15240).

  No change to this plugin's own code -- it inherits all of it from the
  shared library.

## [1.1.20] - 2026-09-30

### Fixed
- The root search gave every candidate move a fresh (-infinity, +infinity)
  window, discarding every cutoff between siblings — most of what alpha-beta
  is for. It now carries the running best score into the window, widened by
  one either way so a move scoring *exactly* the current best still returns
  its true value and the existing tie collection (which picks randomly among
  equal moves, for variety) keeps working.
- The AI plays identically — verified move for move on 40 random positions at
  both depth 3 and depth 4 — in a quarter of the time. On "hard" that takes
  the worst single move from 4.2s to about 1s on a desktop.

## [1.1.15] - 2026-07-31

### Fixed
- `board_widget.lua` referenced Blitbuffer color constants that don't
  exist (COLOR_GRAY_C), which evaluated to `nil` and crashed the
  color-comparison in `paintTo()` as soon as the corresponding
  highlight was drawn. Now uses the correct constant name(s)
  (COLOR_LIGHT_GRAY).

## [1.1.14] - 2026-07-29

### Changed
- Repository and plugin id renamed from `echecs` to `chess`. Existing
  installs are not migrated automatically — Plugin Manager will install
  this as a new plugin, and per-device settings/stats saved under the old
  `echecs` name are left in place but no longer read.

## [1.1.9] - 2026-07-29

### Added
- Chess clock with configurable per-side base time and increment, live
  time display, and time-forfeit handling.
- PGN import/export — save a game to a `.pgn` file or load one back in,
  via a folder/file picker.
- Optional Stockfish/UCI engine as an alternative to the built-in AI,
  used only when a compatible binary is present; falls back safely to
  the built-in engine otherwise.
- Redo — takebacks made with Undo can now be replayed forward again.

### Fixed
- Draw detection only checked the fifty-move rule, so games with
  insufficient material (e.g. king vs. king) or a threefold-repeated
  position never ended in a draw and could continue indefinitely.
  Both conditions are now detected and correctly end the game.
