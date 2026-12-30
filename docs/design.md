# Design

## Scope

The deck draws a terminal spinner while a program does slow work:
`startSpinner` launches the animation in its own task and returns a handle at
once, `statusSpinner` and `updateSpinner` change the text and the animation,
and `removeSpinner` / `finishSpinner` stop it, erase it and restore the
cursor. The catalogue holds 91 animations (`spinnerNames`, `spinnerSize`).

It deliberately is not:

- **A progress bar.** There is no percentage, count or rate; the status text
  is free, so a caller writes `"12 of 40"` itself.
- **Several spinners at once.** Each spinner erases the rows it drew last;
  two on one stream would erase each other, unless each has its own area.
- **Colour.** Frames and status are written as given; a caller that wants
  colour puts the escape sequences in the status text.
- **An app.** It has a scoped name and no `bin`; `examples/demo.j` sits
  outside `src/`, so it is never vendored.

## Decisions

- **The animation runs in a `spawn`ed task.** The caller's slow work then
  needs no hooks or callbacks. `spawn` copies its scope at launch, so the
  task never sees later writes to the caller's variables; a command channel
  in the handle is the only shared state. Every verb takes the handle for
  that reason, and the channel holds 32 commands before a sender waits.
- **The task waits for a command, not for the time to pass.** It blocks in
  `channel.recvTimeout` for what is left of the frame interval, so
  `removeSpinner` returns at once with a slow animation too. A status redraws
  the frame on screen and keeps the interval; an update starts a new one. Off
  a terminal the task only waits for commands.
- **A pure state machine inside the task.** `newState`, `applyCommand`,
  `drewRows`, `advance`, `currentFrame` and `renderBlock` are pure functions
  over `State`, so the whole animation logic is tested without a terminal or
  a task.
- **Off a terminal it draws nothing, but still runs.** `startSpinner` checks
  `os.isTerminal` once, on the chosen stream. When piped or redirected
  nothing is written, yet the task accepts commands as usual, so calling code
  needs no branch. `updateSpinner` does not repeat the check.
- **Standard error by default.** A spinner is decoration; writing it to
  stderr keeps a program's stdout clean for its real output. `STDOUT` is
  opt-in.
- **Forgiving options.** An unknown or empty animation name falls back to
  `dots` (so user input can be passed through), any stream but `STDOUT` means
  `STDERR`, and a negative speed means the animation's own interval. A speed
  the interpreter cannot wait for (over 9223372036854 ms) is refused. Options
  are built with `options(name, label)` so that new fields do not break
  callers.
- **The block never wraps.** A redraw erases only the rows the last block
  occupied, so a wrapped row would stay on screen. The frame is never cut;
  the status gets as many rows as the animation is tall, is broken mid-word
  and cut with `…`; the terminal's last column stays empty (terminals
  disagree on the pending-wrap state); an animation taller than the window
  is clipped to its height minus one, since the cursor-up erase cannot reach
  rows that scrolled off. Width and height are read on every frame, with
  80 by 24 (`FALLBACK_COLS`, `FALLBACK_ROWS`) when they cannot be read.
- **An area is opt-in and never erases a line.** With `row`, `col` or `width`
  set, every row is padded to the width, so a frame overwrites the last one
  and what is beside it stays. The cursor is saved and restored in the same
  write (`ESC 7`, `ESC 8`), so the program's own output goes on where it was
  and the terminal's last column can be used. A frame too wide for its area is
  left out: cutting it could split a wide character.
- **`keepCursor` instead of restoring the state.** A terminal does not
  reliably report whether its cursor is visible, and the question would have
  to be read from the program's own input. The caller knows, so it says so.
- **Measured sizes.** `len` counts runes, not terminal columns, so each
  animation carries its size in columns and rows, and frames are padded to
  it so the status column does not move.
- **Animations from cli-spinners.** 90 animations are ported from the
  `cli-spinners` npm™ package (MIT), so `dots` or `line` look the way users
  expect; `src/frames.j` is generated from its `spinners.json`. One is the
  deck's own: `soccerVertical`, the only multi-row animation.
- **MIT licence**, matching the animation data it carries.

## Errors

The deck throws one error of its own, kind `"clispinner"`, for a speed the
interpreter cannot wait for, before a task starts or a command is sent.
Sending to a removed spinner fails in `channel` with a `"closed"` error, since
`removeSpinner` closes the channel after the task has finished; that is a
programming error, not a condition to handle.

A task that fails (its stream cannot be written, or it was cancelled) closes
the channel, so no sender waits for it, and tries to show the cursor and to
erase its block; a cancelled one may leave the block. `removeSpinner` and
`finishSpinner` then throw what stopped it.

Reading the terminal size never throws (the fallback applies).

## Security and limits

- The deck writes only control sequences it builds itself (erase line,
  cursor up, hide and show cursor) plus the frame and the caller's status.
  A status from elsewhere is written as is; strip control characters from
  untrusted text before showing it.
- The command queue is bounded (32); a sender waits rather than queueing
  without end.
- A running spinner keeps the cursor hidden; a program must call
  `removeSpinner` or `finishSpinner`, also on its error paths.

## Testing and validation

`src/clispinner_test.j` covers the API and the state machine through its
pure functions (commands, frame advance, drawn-row tracking, layout of
multi-row statuses, cutting and clipping), and the task through a command
round trip, a stop during a long interval and a task that ends early, off a
terminal, so nothing is drawn. `src/frames_test.j` checks
the catalogue (sorted names, the default and the fallback, `has`, every
animation usable, the one multi-row animation). Drawing on a real
terminal is checked by hand with `examples/demo.j` (the tour, `multiline` and
`names`). CI runs `tools/check-all.sh`, the full gate, which runs the tour off
a terminal.

## Known limitations and open questions

- Status width is counted in runes, so wide characters (CJK, most emoji) in
  a status can still overflow and wrap.
- A stream change in `updateSpinner` is not re-checked for being a terminal.
- The spinner and the program write to the same terminal from two tasks. A
  frame is one write, but output the program splits over several writes can be
  interleaved with it.

## Dependencies on the interpreter

- The floor is `>=0.29.0`, for `channel.size`, which drains the queued commands
  (0.29.0). The deck also needs `time.fromMilliseconds`, `spawn`, and
  `strings.replicate` in `examples/demo.j`.
- `term.size` and `os.isTerminal`. No capability is required; on
  `jennifer-tiny` `term` is a stub, so the width falls back to 80 columns; the
  spinner draws as usual.
- Bundled modules only; no `[decks]` dependencies.
