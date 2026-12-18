<!-- SPDX-License-Identifier: MIT -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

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

Every verb takes the handle because the handle carries the command channel.
`spawn` deep-copies its scope at launch, so the task never sees later writes to
the caller's variables; the channel is the only shared state. `removeSpinner`
blocks until the task has finished and closes the channel, so sending to a
removed spinner throws a `closed` error. Always call `removeSpinner` or
`finishSpinner`: a running spinner keeps the cursor hidden.

## Options

```jennifer
def o as spinner.Options init spinner.options("dots", "working");
$o.speed = 40;                    # ms per frame; 0 uses the animation's own
$o.stream = spinner.STDOUT;       # default spinner.STDERR
```

Build options with `options(name, label)`: the struct will gain fields, the
call will not. An unknown or empty name falls back to `dots` instead of
throwing, so user input can be passed through; `has(name)` in `src/frames.j`
validates it. Any stream other than `STDOUT` becomes `STDERR`, and a negative
speed becomes 0.

## Off a terminal it draws nothing

Whether the stream is a terminal is checked once, at `startSpinner`. Off a
terminal (piped, redirected) nothing is written, but the task still runs and
accepts commands, so calling code needs no branch. `removeSpinner` then
returns `0`. Changing the stream with `updateSpinner` does not repeat the
check.
