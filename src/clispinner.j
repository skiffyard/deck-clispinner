# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.29.0

/**
 * A terminal spinner that animates in its own `spawn`ed task.
 *
 * `startSpinner` returns a handle immediately. The other verbs send commands
 * over the handle's channel: `spawn` deep-copies its scope at launch, so the
 * channel is the only state the caller and the task share.
 *
 * Off a terminal nothing is drawn, but the task still runs and accepts
 * commands, so calling code needs no branch.
 * @module clispinner
 * @example
 * import "./clispinner.j" as clispinner;
 * def sp as clispinner.Spinner init clispinner.startSpinner(
 *     clispinner.options("dots", "resolving"));
 * clispinner.statusSpinner($sp, "fetching @acme/demo");
 * clispinner.removeSpinner($sp);
 */

use channel;
use convert;
use io;
use math;
use os;
use strings;
use task;
use term;
use time;

import "./frames.j" as frames;

/** Stop the animation, erase the line, and let the task return. */
def const CMD_STOP as string init "stop";
/** Replace the text shown beside the spinner. */
def const CMD_STATUS as string init "status";
/** Replace the animation, its speed, or both. */
def const CMD_UPDATE as string init "update";

/** Commands that may be queued before a sender blocks. */
def const QUEUE as int init 32;

/** Longest frame interval in ms: what the interpreter can wait. */
def const MAX_SPEED as int init 9223372036854;

/** Stream name for standard output. */
export def const STDOUT as string init "stdout";
/** Stream name for standard error, the default. */
export def const STDERR as string init "stderr";

/**
 * How a spinner looks and where it writes. Build one with `options`.
 * @field name {string} catalogue name; unknown or "" falls back to `dots`
 * @field speed {int} frame interval in ms, at most 9223372036854; 0 or less uses the animation's
 *   own
 * @field label {string} initial status text
 * @field stream {string} `STDOUT` or `STDERR`; anything else means `STDERR`
 * @field row {int} screen row to draw at, from 1; 0 is the row the cursor is on
 * @field col {int} screen column to draw at, from 1; 0 is the first
 * @field width {int} columns to draw in, padded with spaces; 0 reaches to the terminal's edge
 * @field keepCursor {bool} never hide or show the cursor, for a program that does it itself; read
 *   by `startSpinner` only
 */
export def struct Options {
    name as string,
    speed as int,
    label as string,
    stream as string,
    row as int,
    col as int,
    width as int,
    keepCursor as bool
};

/**
 * Handle to a running spinner.
 * @field commands {channel of Command} command queue the task reads
 * @field worker {task of int} animating task; yields the frame count
 * @field options {Options} resolved options last sent to the task
 */
export def struct Spinner {
    commands as channel of Command,
    worker as task of int,
    options as Options
};

/**
 * One instruction to a running spinner.
 * @field kind {string} "stop", "status" or "update"; other kinds are ignored
 * @field text {string} new status text, for "status"
 * @field options {Options} new options, for "update"
 */
export def struct Command {
    kind as string,
    text as string,
    options as Options
};

# esc is the escape character, built from its code point because an escape byte
# in source is invisible in a diff.
func esc() {
    return convert.fromCodepoint(27);
}

/** Terminal width assumed when the real one cannot be read. */
export def const FALLBACK_COLS as int init 80;

/** Terminal height assumed when the real one cannot be read. */
export def const FALLBACK_ROWS as int init 24;

/**
 * Control sequence that erases the current line and moves the cursor to its
 * start.
 * @return {string} `\r` then `ESC[2K`
 */
export func eraseLine() as string {
    return "\r" + esc() + "[2K";
}

/**
 * Control sequence that erases the last `rows` lines and leaves the cursor at
 * the start of the topmost one. For one row it equals `eraseLine()`; each
 * further row adds a cursor-up (`ESC[A`) and another erase.
 * @param rows {int} lines the last block occupied; below 1 counts as 1
 * @return {string} erase sequence
 */
export func eraseBlock(rows as int) as string {
    def out as string init eraseLine();
    def i as int init 1;
    while ($i < $rows) {
        $out = $out + esc() + "[A" + eraseLine();
        $i = $i + 1;
    }
    return $out;
}

/**
 * Split a frame on `\n`.
 * @param frame {string} frame text
 * @return {list of string} lines, in order; one for a single-row frame
 */
export func frameRows(frame as string) as list of string {
    return strings.split($frame, "\n");
}

/**
 * Terminal width in columns. Returns `FALLBACK_COLS` (80) when `term.size`
 * throws (not a terminal, stubbed `term`) or reports zero (an unsized
 * pseudo-terminal).
 * @param stream {string} `STDOUT` or `STDERR`
 * @return {int} columns, at least 1
 */
export func terminalWidth(stream as string) as int {
    def cols as int init 0;
    try {
        $cols = term.size($stream).cols;
    } catch (e) {
        $cols = 0;
    }
    if ($cols < 1) {
        return FALLBACK_COLS;
    }
    return $cols;
}

/**
 * Terminal height in rows, or `FALLBACK_ROWS` (24) when it cannot be read.
 * @param stream {string} `STDOUT` or `STDERR`
 * @return {int} rows, at least 1
 */
export func terminalHeight(stream as string) as int {
    def rows as int init 0;
    try {
        $rows = term.size($stream).rows;
    } catch (e) {
        $rows = 0;
    }
    if ($rows < 1) {
        return FALLBACK_ROWS;
    }
    return $rows;
}

/**
 * Rows a spinner may draw: `wanted`, capped at the terminal height minus one.
 * A taller block would scroll the terminal, and the cursor-up erase cannot
 * reach rows that scrolled off the top.
 * @param stream {string} `STDOUT` or `STDERR`
 * @param wanted {int} animation height
 * @return {int} rows to draw, at least 1
 */
export func visibleRows(stream as string, wanted as int) as int {
    return capRows($wanted, terminalHeight($stream) - 1);
}

# capRows caps a height at the rows there are, never below 1.
func capRows(wanted as int, room as int) {
    if ($room < 1 or $wanted < 1) {
        return 1;
    }
    if ($wanted > $room) {
        return $room;
    }
    return $wanted;
}

/**
 * Keep the first `maxRows` rows of a frame. Rows are dropped, not scaled.
 * @param frame {string} frame text
 * @param maxRows {int} most rows to keep; below 1 keeps the whole frame
 * @return {string} clipped frame
 */
export func clipFrame(frame as string, maxRows as int) as string {
    def rows as list of string init frameRows($frame);
    if (len($rows) <= $maxRows or $maxRows < 1) {
        return $frame;
    }
    def out as list of string init [];
    def i as int init 0;
    while ($i < $maxRows) {
        $out[] = $rows[$i];
        $i = $i + 1;
    }
    return strings.join($out, "\n");
}

/**
 * Trim text to `budget` runes, ending a cut text with `…` (counted in the
 * budget). Runes, not display columns: the interpreter has no character-width
 * table, so wide characters can still overflow.
 * @param status {string} text to fit
 * @param budget {int} runes available
 * @return {string} the text, the trimmed text, or "" when `budget` is below 1
 */
export func fitStatus(status as string, budget as int) as string {
    if ($budget < 1) {
        return "";
    }
    if (len($status) <= $budget) {
        return $status;
    }
    if ($budget == 1) {
        return "…";
    }
    return $status[..$budget - 1] + "…";
}

# markCut ends a line with an ellipsis to show text was dropped, giving up a
# character when the line already fills its width. fitStatus would leave an
# exactly-full line alone; here the line fits but what followed it did not.
func markCut(line as string, width as int) {
    if ($width < 1) {
        return "";
    }
    if (len($line) < $width) {
        return $line + "…";
    }
    return $line[..$width - 1] + "…";
}

/**
 * Break text into chunks of at most `width` runes, cutting mid-word. A status
 * box is a fixed shape: a word-aware wrap leaves ragged gaps and fails on a word
 * longer than the box.
 * @param text {string} text to break
 * @param width {int} most runes per chunk
 * @return {list of string} chunks; `[""]` for empty text, `[]` when `width` < 1
 */
export func wrapHard(text as string, width as int) as list of string {
    def out as list of string init [];
    if ($width < 1) {
        return $out;
    }
    if ($text == "") {
        $out[] = "";
        return $out;
    }
    def i as int init 0;
    while ($i < len($text)) {
        def end as int init $i + $width;
        if ($end > len($text)) {
            $end = len($text);
        }
        $out[] = $text[$i..$end];
        $i = $end;
    }
    return $out;
}

/**
 * Lay a status out in at most `rows` lines of at most `width` runes. Its `\n`
 * breaks are kept, long lines are cut with `wrapHard`, and when text is left
 * over the last line ends in `…`.
 * @param status {string} message, may contain `\n`
 * @param rows {int} spinner height, the most lines the message may use
 * @param width {int} runes available to the right of the spinner
 * @return {list of string} lines; empty for blank text or a budget below 1
 */
export func layoutStatus(status as string, rows as int, width as int) as list of string {
    def out as list of string init [];
    if ($rows < 1 or $width < 1 or strings.trim($status) == "") {
        return $out;
    }
    def pieces as list of string init [];
    for (def line in strings.split($status, "\n")) {
        for (def piece in wrapHard($line, $width)) {
            $pieces[] = $piece;
        }
        if (len($pieces) > $rows) {
            break; # enough to fill the rows and to know that text is left over
        }
    }
    def i as int init 0;
    while ($i < len($pieces) and $i < $rows) {
        $out[] = $pieces[$i];
        $i = $i + 1;
    }
    if (len($pieces) > $rows) {
        $out[$rows - 1] = markCut($out[$rows - 1], $width);
    }
    return $out;
}

/**
 * Compose a frame and its status into the block to write, exactly as tall as
 * the frame and, unless the frame alone is wider, at most `width - 1` runes
 * wide, so it does not wrap. The status
 * starts beside the first row and gets `width - frameCols - 2` runes per row
 * (one separating space, the last column left empty); see `layoutStatus`.
 * Beside a frame of 0 columns there is no separating space. The frame is never
 * cut.
 *
 * The last column stays empty because a line ending at the edge leaves the
 * cursor in the pending-wrap state, and terminals disagree on what the next
 * newline does.
 * @param frame {string} current frame
 * @param status {string} text beside it, may contain `\n`
 * @param frameCols {int} measured frame width, from the catalogue
 * @param width {int} terminal width
 * @return {string} block to write, rows joined with "\n"
 */
export func renderBlock(
    frame as string,
    status as string,
    frameCols as int,
    width as int) as string {
    def rows as list of string init frameRows($frame);
    def gap as string init "";
    if ($frameCols > 0) {
        $gap = " ";
    }
    def lines as list of string init layoutStatus(
        $status,
        len($rows),
        $width - $frameCols - len($gap) - 1);
    def out as list of string init [];
    def i as int init 0;
    while ($i < len($rows)) {
        if ($i < len($lines) and not ($lines[$i] == "")) {
            $out[] = $rows[$i] + $gap + $lines[$i];
        } else {
            $out[] = $rows[$i];
        }
        $i = $i + 1;
    }
    return strings.join($out, "\n");
}

# positioned reports whether options draw in an area of their own instead of
# taking the whole line.
func positioned(opts as Options) {
    return $opts.row > 0 or $opts.col > 0 or $opts.width > 0;
}

# fitArea fills in the column and the width a positioned spinner draws with,
# cut at the terminal's edge; a width of 0 means the area is off the screen
# (a terminal would move a row past its last one back onto it).
# The last column may be used: areaText writes no newline and puts the cursor
# back, so a pending wrap never happens.
func fitArea(opts as Options, cols as int, height as int) {
    def out as Options init $opts;
    if ($out.col < 1) {
        $out.col = 1;
    }
    def room as int init $cols - $out.col + 1;
    if ($room < 0 or $out.row > $height) {
        $room = 0;
    }
    if ($out.width < 1 or $out.width > $room) {
        $out.width = $room;
    }
    return $out;
}

# areaText writes lines at an area's place. The cursor is saved and put back in
# the same write, so the program's own output goes on where it was.
func areaText(area as Options, lines as list of string) {
    if ($area.width < 1) {
        return "";
    }
    def out as string init esc() + "7";
    for (def i in 0..len($lines)) {
        if ($area.row > 0) {
            $out = $out + esc() + "[{$area.row + $i};{$area.col}H";
        } else {
            if ($i > 0) {
                $out = $out + esc() + "[B";
            }
            $out = $out + esc() + "[{$area.col}G";
        }
        $out = $out + $lines[$i];
    }
    return $out + esc() + "8";
}

# blankLines is an area's worth of spaces.
func blankLines(rows as int, width as int) {
    def out as list of string init [];
    for (def i in 0..$rows) {
        $out[] = strings.replicate(" ", $width);
    }
    return $out;
}

# areaLines lays a frame and its status out in rows of exactly `width` columns.
# A frame wider than that is left out: cutting it could split a wide character,
# and drawing it would write over what is beside the area.
func areaLines(frame as string, status as string, frameCols as int, width as int) {
    def rows as list of string init frameRows($frame);
    def fits as bool init $frameCols <= $width;
    def budget as int init $width;
    if ($fits and $frameCols > 0) {
        $budget = $width - $frameCols - 1;
    }
    def lines as list of string init layoutStatus($status, len($rows), $budget);
    def out as list of string init [];
    for (def i in 0..len($rows)) {
        def line as string init "";
        def used as int init 0;
        if ($fits) {
            $line = $rows[$i];
            $used = $frameCols;
        }
        if ($i < len($lines) and not ($lines[$i] == "")) {
            if ($used > 0) {
                $line = $line + " ";
                $used = $used + 1;
            }
            $line = $line + $lines[$i];
            $used = $used + len($lines[$i]);
        }
        $out[] = $line + strings.replicate(" ", $width - $used);
    }
    return $out;
}

/**
 * Control sequence that hides the cursor.
 * @return {string} `ESC[?25l`
 */
export func hideCursor() as string {
    return esc() + "[?25l";
}

/**
 * Control sequence that shows the cursor. Every path that hides it must write
 * this, including failure paths.
 * @return {string} `ESC[?25h`
 */
export func showCursor() as string {
    return esc() + "[?25h";
}

/**
 * Options with speed 0 and stream `STDERR`, drawing on the whole line. Use this
 * instead of a struct literal: the struct will gain fields, this call will not.
 * @param name {string} catalogue name, or "" for the default
 * @param label {string} initial status text
 * @return {Options} options for `startSpinner` or `updateSpinner`
 */
export func options(name as string, label as string) as Options {
    return Options{
        name: $name,
        speed: 0,
        label: $label,
        stream: STDERR,
        row: 0,
        col: 0,
        width: 0,
        keepCursor: false
    };
}

/**
 * Normalise options: an unknown or empty name becomes `frames.DEFAULT_NAME`,
 * any stream but `STDOUT` becomes `STDERR`, a negative speed, row, column or
 * width becomes 0.
 * @param opts {Options} options as supplied
 * @return {Options} resolved options
 * @throws {Error} kind "clispinner" when the speed is longer than the
 *   interpreter can wait (9223372036854 ms)
 */
export func resolveOptions(opts as Options) as Options {
    def out as Options init $opts;
    if ($out.name == "" or not frames.has($out.name)) {
        $out.name = frames.DEFAULT_NAME;
    }
    if (not ($out.stream == STDOUT)) {
        $out.stream = STDERR;
    }
    if ($out.speed > MAX_SPEED) {
        throw Error{
            kind: "clispinner",
            message: "clispinner: the speed is at most {MAX_SPEED} ms, got {$out.speed}"
        };
    }
    if ($out.speed < 0) {
        $out.speed = 0;
    }
    if ($out.row < 0) {
        $out.row = 0;
    }
    if ($out.col < 0) {
        $out.col = 0;
    }
    if ($out.width < 0) {
        $out.width = 0;
    }
    return $out;
}

/**
 * Frame interval: `opts.speed` when positive, else the animation's own.
 * @param opts {Options} resolved options
 * @return {int} interval in milliseconds
 */
export func intervalOf(opts as Options) as int {
    if ($opts.speed > 0) {
        return $opts.speed;
    }
    return frames.get($opts.name).interval;
}

/**
 * Join a frame and its status with one space, with no width limit or erase
 * sequence. A blank status gives the frame alone. The task draws with
 * `renderBlock`.
 * @param frame {string} current frame
 * @param status {string} text beside it, "" for none
 * @return {string} the line
 */
export func renderLine(frame as string, status as string) as string {
    if (strings.trim($status) == "") {
        return $frame;
    }
    return $frame + " " + $status;
}

# writeTo writes a partial line to the chosen stream, with no newline. io.printf
# flushes per call, so a frame appears as soon as it is written.
func writeTo(stream as string, s as string) {
    if ($stream == STDOUT) {
        io.printf("%s", $s);
    } else {
        io.eprintf("%s", $s);
    }
}

/**
 * Whether a stream is a terminal. `startSpinner` checks this once; when false
 * the spinner writes nothing.
 * @param stream {string} `STDOUT` or `STDERR`
 * @return {bool} true for a terminal
 */
export func drawable(stream as string) as bool {
    return os.isTerminal($stream);
}

/**
 * State of the animating task. It changes only through the pure functions
 * `applyCommand`, `drewRows` and `advance`, so tests can drive it without a
 * terminal.
 * @field options {Options} options in force
 * @field spec {frames.Frames} animation the options select
 * @field status {string} text beside the spinner
 * @field index {int} next frame to draw, not wrapped
 * @field drawn {int} frames written
 * @field rows {int} lines the block on screen occupies, for the next erase
 * @field shown {Options} options the block on screen was drawn with
 * @field stopped {bool} whether a stop command has arrived
 */
export def struct State {
    options as Options,
    spec as frames.Frames,
    status as string,
    index as int,
    drawn as int,
    rows as int,
    shown as Options,
    stopped as bool
};

/**
 * Initial state: frame 0, nothing drawn, status set to the label, `rows` 1.
 * @param opts {Options} resolved options
 * @return {State} initial state
 */
export func newState(opts as Options) as State {
    return State{
        options: $opts,
        spec: frames.get($opts.name),
        status: $opts.label,
        index: 0,
        drawn: 0,
        # One, not the animation's height: nothing is on screen yet, and a
        # taller first erase would wipe what the program printed before.
        rows: 1,
        shown: $opts,
        stopped: false
    };
}

/**
 * Apply one command. "stop" only sets `stopped`. "status" replaces the status.
 * "update" resolves the new options, switches the animation, sets the status to
 * the new label and restarts at frame 0. Unknown kinds change nothing.
 * @param st {State} state before the command
 * @param c {Command} command to apply
 * @return {State} state after it
 */
export func applyCommand(st as State, c as Command) as State {
    def out as State init $st;
    if ($c.kind == CMD_STOP) {
        $out.stopped = true;
        return $out;
    }
    if ($c.kind == CMD_STATUS) {
        $out.status = $c.text;
        return $out;
    }
    if ($c.kind == CMD_UPDATE) {
        $out.options = resolveOptions($c.options);
        $out.spec = frames.get($out.options.name);
        $out.status = $out.options.label;
        $out.index = 0;
    }
    return $out;
}

/**
 * Record the rows just written, so the next erase undoes exactly those. It is
 * tracked, not recomputed, because after an update the screen still shows the
 * previous animation's height.
 * @param st {State} state that just drew
 * @param rows {int} rows written
 * @return {State} state with `rows` set
 */
export func drewRows(st as State, rows as int) as State {
    def out as State init $st;
    $out.rows = $rows;
    return $out;
}

/**
 * Frame to draw next: `index` modulo the frame count.
 * @param st {State} current state
 * @return {string} frame text
 */
export func currentFrame(st as State) as string {
    return $st.spec.frames[$st.index % len($st.spec.frames)];
}

/**
 * Move to the next frame, incrementing `drawn` only when `counted`.
 * @param st {State} current state
 * @param counted {bool} whether a frame was written
 * @return {State} advanced state
 */
export func advance(st as State, counted as bool) as State {
    def out as State init $st;
    if ($counted) {
        $out.drawn = $out.drawn + 1;
    }
    $out.index = $out.index + 1;
    return $out;
}

# eraseShown removes the block on screen: its line, or its area blanked where it
# was drawn, cut at an edge that may have moved since.
func eraseShown(st as State, cols as int, height as int) {
    if (not positioned($st.shown)) {
        return eraseBlock($st.rows);
    }
    if ($st.drawn == 0) {
        return "";
    }
    def area as Options init fitArea($st.shown, $cols, $height);
    return areaText($area, blankLines($st.rows, $area.width));
}

# Drawn is what to write for a frame, and the state once it is written.
def struct Drawn {
    text as string,
    state as State
};

# drawFrame composes the current frame for a terminal of `cols` by `height`:
# the erase of what is on screen and the new block. An area drawn again in the
# same place is written over instead of erased, so it does not flicker.
func drawFrame(st as State, cols as int, height as int) {
    def out as State init $st;
    if (not positioned($st.options)) {
        def block as string init renderBlock(
            clipFrame(currentFrame($st), capRows($st.spec.rows, $height - 1)),
            $st.status,
            $st.spec.cols,
            $cols);
        $out = drewRows($out, len(frameRows($block)));
        $out.shown = $st.options;
        def before as string init eraseShown($st, $cols, $height);
        if (positioned($st.shown)) {
            $before = $before + eraseLine();
        }
        return Drawn{text: $before + $block, state: $out};
    }
    def area as Options init fitArea($st.options, $cols, $height);
    def room as int init $height;
    if ($area.row > 0) {
        $room = $height - $area.row + 1;
    }
    def lines as list of string init areaLines(
        clipFrame(currentFrame($st), capRows($st.spec.rows, $room)),
        $st.status,
        $st.spec.cols,
        $area.width);
    def text as string init "";
    def same as bool init positioned($st.shown) and $st.rows == len($lines) and
        $st.shown.row == $area.row and $st.shown.col == $area.col and
        $st.shown.width == $area.width and $st.shown.stream == $area.stream;
    if ($st.drawn > 0 and not $same) {
        $text = eraseShown($st, $cols, $height);
    }
    $out = drewRows($out, len($lines));
    $out.shown = $area;
    return Drawn{text: $text + areaText($area, $lines), state: $out};
}

# redrawn steps back to the frame on screen, so a new status shows at once
# without moving the animation on.
func redrawn(st as State) {
    def out as State init $st;
    if ($out.index > 0) {
        $out.index = $out.index - 1;
    }
    return $out;
}

# nowMs is the time in milliseconds.
func nowMs() {
    return time.unixMilliseconds(time.now());
}

# commandWithin takes the next command, waiting at most `ms`; one with an empty
# kind when none came.
func commandWithin(cmds as channel of Command, ms as int) {
    try {
        return channel.recvTimeout($cmds, $ms);
    } catch (e) {
        if ($e.kind != "timeout") {
            throw $e;
        }
    }
    def none as Command;
    return $none;
}

# drawState writes the current frame and moves on to the next one.
func drawState(st as State) {
    def d as Drawn init drawFrame(
        $st,
        terminalWidth($st.options.stream),
        terminalHeight($st.options.stream));
    writeTo($st.options.stream, $d.text);
    return advance($d.state, true);
}

# erased removes what a state has on screen.
func erased(st as State) {
    return eraseShown($st, terminalWidth($st.options.stream), terminalHeight($st.options.stream));
}

# Running is the state of a drawing task and when its next frame is due, in
# milliseconds.
def struct Running {
    state as State,
    due as int
};

# step waits for the next frame or a command, whichever comes first, and draws.
# It does not sleep, so a command is acted on at once: a status redraws the
# frame on screen, an update starts a new interval. A status does not extend
# the interval, so a burst of them neither stops nor speeds up the animation.
func step(run as Running, cmds as channel of Command) {
    def st as State init $run.state;
    def every as int init intervalOf($st.options);
    # never longer than an interval, should the clock be set back
    def left as int init math.min(math.max($run.due - nowMs(), 0), $every);
    def c as Command init commandWithin($cmds, $left);
    if ($c.kind == "") {
        return Running{state: drawState($st), due: nowMs() + $every};
    }
    def due as int init $run.due;
    def updated as bool init $c.kind == CMD_UPDATE;
    $st = applyCommand($st, $c);
    # what is queued is applied before drawing
    while (not $st.stopped and channel.size($cmds) > 0) {
        $c = channel.recv($cmds);
        $updated = $updated or $c.kind == CMD_UPDATE;
        $st = applyCommand($st, $c);
    }
    if ($st.stopped) {
        return Running{state: $st, due: $due};
    }
    if ($updated) {
        $due = nowMs() + intervalOf($st.options);
    } else {
        $st = redrawn($st);
    }
    return Running{state: drawState($st), due: $due};
}

# listening is the task off a terminal: it takes commands and draws nothing.
func listening(st as State, cmds as channel of Command) {
    def out as State init $st;
    while (not $out.stopped) {
        $out = applyCommand($out, channel.recv($cmds));
    }
    return $out.drawn;
}

# animate is the body of the task: it returns the frames drawn. When it fails,
# the cursor is shown again and the block erased as far as the stream still
# takes it, and the command channel is closed: a sender gets "closed" instead
# of waiting for a task that is gone.
func animate(o as Options, cmds as channel of Command, draw as bool) {
    errdefer channel.close($cmds);
    def st as State init newState($o);
    if (not $draw) {
        return listening($st, $cmds);
    }
    def shown as string init "";
    if (not $o.keepCursor) {
        $shown = showCursor();
    }
    def run as Running init Running{state: $st, due: 0};
    try {
        if (not $o.keepCursor) {
            writeTo($o.stream, hideCursor());
        }
        $run = Running{state: drawState($st), due: nowMs() + intervalOf($o)};
        while (not $run.state.stopped) {
            $run = step($run, $cmds);
        }
    } catch (e) {
        # the cursor first: composing the erase stops at once in a cancelled task
        writeTo($run.state.options.stream, $shown);
        writeTo($run.state.options.stream, erased($run.state));
        throw $e;
    }
    writeTo($run.state.options.stream, erased($run.state) + $shown);
    return $run.state.drawn;
}

/**
 * Launch the animating task and return at once. Whether to draw is decided
 * here, from `drawable` on the resolved stream, and not re-checked later.
 *
 * Pass the handle to `removeSpinner` or `finishSpinner`: until then the task
 * runs and, on a terminal, the cursor stays hidden (unless `keepCursor` is set).
 *
 * With `row`, `col` or `width` set it draws only in that area, padded with
 * spaces, and puts the cursor back after every frame; the rest of the row is
 * left alone.
 *
 * When the task fails (the stream cannot be written), it shows the cursor
 * again and ends: the next command throws kind "closed", and `removeSpinner`
 * throws what stopped it.
 * @param opts {Options} see `options`
 * @return {Spinner} handle for the other verbs
 * @throws {Error} kind "clispinner" when the speed is out of range
 */
export func startSpinner(opts as Options) as Spinner {
    def o as Options init resolveOptions($opts);
    def cmds as channel of Command init channel.make(QUEUE);
    def draw as bool init drawable($o.stream);
    def worker as task of int init spawn {
        return animate($o, $cmds, $draw);
    };
    return Spinner{commands: $cmds, worker: $worker, options: $o};
}

/**
 * Replace a running spinner's options and restart at frame 0. The status is
 * reset to `opts.label`. A stream change does not re-check `drawable`, and
 * `keepCursor` stays as the spinner was started. To keep a position, change the
 * fields of `sp.options` instead of building new options.
 * @param sp {Spinner} running spinner
 * @param opts {Options} complete new options, not a partial update
 * @return {Spinner} handle with `options` updated; use it from now on
 * @throws {Error} kind "closed" when the spinner was already removed or its
 *   task failed; kind "clispinner" when the speed is out of range
 */
export func updateSpinner(sp as Spinner, opts as Options) as Spinner {
    def o as Options init resolveOptions($opts);
    channel.send($sp.commands, Command{kind: CMD_UPDATE, text: "", options: $o});
    def out as Spinner init $sp;
    $out.options = $o;
    return $out;
}

/**
 * Replace the status text.
 * @param sp {Spinner} running spinner
 * @param msg {string} new status; "" leaves the spinner bare
 * @return {Spinner} the same handle
 * @throws {Error} kind "closed" when the spinner was already removed or its
 *   task failed
 */
export func statusSpinner(sp as Spinner, msg as string) as Spinner {
    channel.send($sp.commands, Command{kind: CMD_STATUS, text: $msg, options: $sp.options});
    return $sp;
}

/**
 * Stop a spinner, erase its block and, unless `keepCursor` was set, show the
 * cursor. Blocks until the task
 * has finished, then closes the command channel, so nothing is written after it
 * returns.
 * @param sp {Spinner} spinner to stop
 * @return {int} frames drawn, a redraw for a new status included; 0 off a terminal
 * @throws {Error} kind "closed" when the spinner was already removed; what
 *   stopped the task when it failed
 */
export func removeSpinner(sp as Spinner) as int {
    try {
        channel.send($sp.commands, Command{kind: CMD_STOP, text: "", options: $sp.options});
    } catch (e) {
        if ($e.kind == "closed") {
            # a task that failed closed the channel: this throws its error
            task.wait($sp.worker);
        }
        throw $e;
    }
    def drawn as int init task.wait($sp.worker);
    channel.close($sp.commands);
    return $drawn;
}

/**
 * `removeSpinner`, then write `mark msg` and a newline to the spinner's stream,
 * cut to the terminal width like a status. Writes this line even off a
 * terminal; writes nothing when both are blank. On a terminal, a spinner with a
 * position leaves the line in its area, with no newline.
 * @param sp {Spinner} spinner to stop
 * @param mark {string} leading symbol, such as a check mark; "" for none
 * @param msg {string} line to leave behind
 * @return {int} frames drawn, a redraw for a new status included; 0 off a terminal
 * @throws {Error} kind "closed" when the spinner was already removed; what
 *   stopped the task when it failed
 */
export func finishSpinner(sp as Spinner, mark as string, msg as string) as int {
    def drawn as int init removeSpinner($sp);
    if (positioned($sp.options) and drawable($sp.options.stream)) {
        if (strings.trim($mark + $msg) == "") {
            return $drawn;
        }
        def area as Options init fitArea(
            $sp.options,
            terminalWidth($sp.options.stream),
            terminalHeight($sp.options.stream));
        writeTo(
            $sp.options.stream,
            areaText($area, areaLines($mark, $msg, len($mark), $area.width)));
        return $drawn;
    }
    def line as string init renderBlock($mark, $msg, len($mark), terminalWidth($sp.options.stream));
    if (strings.trim($line) == "") {
        return $drawn;
    }
    writeTo($sp.options.stream, $line + "\n");
    return $drawn;
}

/**
 * Room an animation needs.
 * @field cols {int} terminal columns every frame occupies
 * @field rows {int} lines every frame occupies
 */
export def struct Size {
    cols as int,
    rows as int
};

/**
 * Measured size of an animation, in terminal columns, not runes: an emoji is
 * one rune and two columns.
 * @param name {string} catalogue name; unknown falls back to `dots`
 * @return {Size} columns and rows
 */
export func spinnerSize(name as string) as Size {
    def spec as frames.Frames init frames.get($name);
    return Size{cols: $spec.cols, rows: $spec.rows};
}

/**
 * All catalogue names, for a `--spinner` flag's help or a picker.
 * @return {list of string} names, sorted
 */
export func spinnerNames() as list of string {
    return frames.names();
}

/**
 * Whether the catalogue has a name, to check user input: every other function
 * falls back to `dots` for an unknown one.
 * @param name {string} catalogue name
 * @return {bool} true when it is known
 */
export func hasSpinner(name as string) as bool {
    return frames.has($name);
}

/**
 * Frames of an animation, for a program that draws them itself. `spinnerSize`
 * is the room they need and `intervalOf(options(name, ""))` their interval.
 * `frames.get` returns all of it as one struct.
 * @param name {string} catalogue name; unknown falls back to `dots`
 * @return {list of string} frames in order, all padded to the same width
 */
export func spinnerFrames(name as string) as list of string {
    return frames.get($name).frames;
}
