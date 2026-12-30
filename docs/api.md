# API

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
