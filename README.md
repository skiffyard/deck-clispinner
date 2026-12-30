# @skiffyard/clispinner

[![version](https://img.shields.io/github/v/tag/skiffyard/deck-clispinner?sort=semver&label=version)](https://registry.jennifer-lang.dev/deck/skiffyard/clispinner)

A terminal spinner for Jennifer. The animation runs in its own `spawn`ed task,
so the caller carries on with the slow work while it spins.

**[Documentation](https://skiffyard.github.io/deck-clispinner/)**

This deck is part of [Skiffyard](https://github.com/skiffyard), small community decks for [Jennifer](https://jennifer-lang.dev/).

```toml
[decks]
"@skiffyard/clispinner" = "^0.7.0"
```

`jvc install` vendors it to `vendor/skiffyard/clispinner/`. Import it by its scoped
name, not by a path into `vendor/`:

```jennifer
import "@skiffyard/clispinner/" as spinner;

def sp as spinner.Spinner init spinner.startSpinner(
    spinner.options("dots", "resolving the dependency graph"));

$sp = spinner.statusSpinner($sp, "fetching @acme/demo 0.1.0");
$sp = spinner.updateSpinner($sp, spinner.options("bouncingBar", "vendoring"));

spinner.finishSpinner($sp, "ok", "installed 3 decks");
```

## API

| Call | Does |
| ---- | ---- |
| `startSpinner(opts)` | launch the animation; returns a handle immediately |
| `updateSpinner(sp, opts)` | replace animation, speed, label and stream; restarts the frame index |
| `statusSpinner(sp, msg)` | replace the text to the right of the spinner |
| `removeSpinner(sp)` | stop the task, erase the block, restore the cursor; returns frames drawn |
| `finishSpinner(sp, mark, msg)` | `removeSpinner`, then print `mark msg` as a line that stays |
| `options(name, label)` | an `Options` with defaults filled in |
| `spinnerNames()` | all 91 animation names, sorted |
| `spinnerSize(name)` | the animation's `Size` (`cols`, `rows`) |
| `hasSpinner(name)` | whether the catalogue has the name |
| `spinnerFrames(name)` | the animation's frames, for drawing them yourself |

Every verb takes the handle because the handle carries the command channel.
`spawn` deep-copies its scope at launch, so the task never sees later writes to
the caller's variables; the channel is the only shared state. `removeSpinner`
blocks until the task has finished and closes the channel, so sending to a
removed spinner throws a `closed` error. Always call `removeSpinner` or
`finishSpinner`: a running spinner keeps the cursor hidden.

When the task fails (its stream cannot be written), the next command throws
`closed`, and `removeSpinner` or `finishSpinner` throws what stopped it.

## Options

```jennifer
def o as spinner.Options init spinner.options("dots", "working");
$o.speed = 40;                    # ms per frame; 0 uses the animation's own
$o.stream = spinner.STDOUT;       # default spinner.STDERR
$o.row = 3;                       # from 1; 0 is the row the cursor is on
$o.col = 10;                      # from 1; 0 is the first column
$o.width = 24;                    # 0 reaches to the terminal's edge
$o.keepCursor = true;             # never hide or show the cursor
```

Build options with `options(name, label)`: the struct will gain fields, the
call will not. An unknown or empty name falls back to `dots` instead of
throwing, so user input can be passed through; `hasSpinner(name)` validates
it. Any stream other than `STDOUT` becomes `STDERR`, and a negative
speed becomes 0. A speed over 9223372036854 ms, which the interpreter cannot
wait for, throws kind `"clispinner"`.

## In a full-screen program

With `row`, `col` or `width` set, the spinner draws only in that area and
leaves the rest of the row alone. Each row is padded with spaces to the width,
the status is cut to it, and the cursor is put back after every frame.
`removeSpinner` blanks the area; `finishSpinner` leaves `mark msg` in it, with
no newline. An area is cut at the terminal's edge, and one outside the
terminal is not drawn. A frame wider than the area is left out.

- Set `keepCursor` when the program hides the cursor itself. A terminal does
  not tell whether its cursor is visible, so the spinner cannot restore it.
- `updateSpinner` takes complete options: to keep the position, change the
  fields of `$sp.options` instead of building new ones.
- The spinner writes from its own task. Write each of your own positioned
  outputs (cursor move and text) in one call, or a frame can land between them.

To draw the frames in your own loop, use `spinnerFrames(name)`,
`spinnerSize(name)` and `intervalOf(options(name, ""))`. The catalogue module
`frames.j` is public API too: `frames.get(name)` returns all of it as one
`Frames` struct.

```jennifer
import "@skiffyard/clispinner/frames.j" as frames;

def f as frames.Frames init frames.get("moon");   # name, interval, cols, rows, frames
```

## Off a terminal it draws nothing

Whether the stream is a terminal is checked once, at `startSpinner`. Off a
terminal (piped, redirected) nothing is written, but the task still runs and
accepts commands, so calling code needs no branch. `removeSpinner` then
returns `0`. Changing the stream with `updateSpinner` does not repeat the
check.

## Layout

Each animation carries its measured size, because `len` counts runes, not
terminal columns: `moon` is one emoji plus a space, 2 runes and 3 columns.
`material` is 20 columns by 1 row.

The block never wraps, because a redraw erases only the rows the last block
occupied and a wrapped row would stay on screen:

- The frame is never cut. The status is cut, with an ellipsis (`…`).
- The status gets as many rows as the animation is tall. Its own `\n` breaks
  are honoured within that budget; long lines are broken mid-word; text past
  the last row is dropped and the cut marked with `…`.
- The terminal's last column stays empty. A line ending at the edge leaves the
  cursor in the pending-wrap state, and terminals disagree on what the next
  newline does.
- An animation taller than the window is clipped to the window height minus
  one row (`soccerVertical` in a nine-row window draws eight rows). Without
  this the terminal scrolls and the erase cannot reach the top rows.

Width and height are read on every frame. When they cannot be read the
spinner assumes 80 columns by 24 rows (`FALLBACK_COLS`, `FALLBACK_ROWS`).
Status width is counted in runes, so wide characters in a status can still
overflow.

```jennifer
spinner.statusSpinner($sp, "resolving\n  @acme/alpha\n  @acme/beta");
```

## The animations

90 animations are ported from
[cli-spinners](https://github.com/sindresorhus/cli-spinners) (MIT), so `dots`
or `line` looks the way users expect. Frames are padded to the animation's
width so the status column does not move. `soccerVertical` (2 columns by 12
rows) is this deck's own: `soccerHeader` turned on its side, the only
multi-row animation. `src/frames.j` is generated from upstream's
`spinners.json`; regenerate it instead of editing it by hand.

## Development

```sh
tools/check-all.sh                     # the full gate, as CI runs it
jennifer test src/clispinner_test.j    # API and state machine
jennifer test src/frames_test.j        # the catalogue
tools/check-docs.sh                    # docs against the code
tools/pack.sh dist                     # build the release archive
examples/demo.j                        # the tour, in a terminal
examples/demo.j multiline              # soccerVertical and a multi-row status
examples/demo.j names                  # list every spinner
```

The tests run off a terminal, so nothing is drawn. The state machine is tested
through its pure functions (`applyCommand`, `advance`, `currentFrame`,
`renderBlock`) and the task through the command round trip.

## Licence

MIT, see [LICENSE](LICENSE). Copyright (C) 2026 mplx &lt;mplx@jennifer-lang.dev&gt;.
Animation data from cli-spinners, MIT.
