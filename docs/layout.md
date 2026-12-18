<!-- SPDX-License-Identifier: MIT -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# Layout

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

The full API, with every signature, is in the [cheatsheet](cheatsheet.md).
