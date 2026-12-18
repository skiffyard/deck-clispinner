<!-- SPDX-License-Identifier: MIT -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# @skiffyard/clispinner

A terminal spinner for Jennifer. The animation runs in its own `spawn`ed task,
so the caller carries on with the slow work while it spins.

This deck is part of [Skiffyard](https://github.com/skiffyard), small community decks for [Jennifer](https://jennifer-lang.dev/).

```toml
[decks]
"@skiffyard/clispinner" = "^0.5.0"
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

## Guides

| Page | What it covers |
|---|---|
| [API](api.md) | starting, updating and stopping a spinner, options, and non-terminal output |
| [Layout](layout.md) | measured frame sizes, and the animations |
