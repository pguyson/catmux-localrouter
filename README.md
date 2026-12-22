# Local Model Router

A bar widget for Omarchy that routes coding agents (pi, omp, `omarchy agent`) to whichever local text model is running.
One text model runs at a time on this machine — memory fits one — so "the running one" is the route, and this plugin keeps every place that stores a model name pointed at it.

## What it does

- Shows the running local model in the bar (dimmed `No local model` when nothing runs, `Loading…` while one loads).
- **Left-click** opens `switch` in a terminal: pick another installed model, and it stops the current one, starts the pick, waits until it answers, then rewrites the agent configs.
- **Right-click** runs `route`: rewrites the agent configs for the model already running, then opens `omarchy agent` on it.
- `route` also runs by hand, e.g. after `omarchy models start <recipe>`.

## Install

This is a user plugin, not a package. Copy the folder:

```sh
cp -r catmux.localrouter ~/.config/omarchy/plugins/
chmod +x ~/.config/omarchy/plugins/catmux.localrouter/{route,switch}
omarchy plugin validate ~/.config/omarchy/plugins/catmux.localrouter
omarchy bar put catmux.localrouter --section right
```

Saving any file in the folder reloads it on the bar. Prerequisites: `jq`, `node`, and `omarchy-models` (all present on Omarchy).

## Files

| File | Role |
|---|---|
| `manifest.json` | Plugin metadata; `bar-widget` kind, entry point `BarWidget.qml`. |
| `BarWidget.qml` | Display only. Watches `status.json`, renders the running model, dispatches clicks. |
| `route` | Finds the running model, rewrites the agent configs, then launches `omarchy agent` (unless `--no-launch`). |
| `switch` | Stops the running model, starts a chosen one, waits, then runs `route --no-launch`. |
| `test.sh` | The checks `AGENTS.md` requires, on copies in a throwaway `HOME`, with omp as the judge of `models.yml`. `.githooks/pre-commit` runs it. |
| `i18n/en.json` | Widget strings (`loading`, `none`, `tooltip`, `tooltipNone`). |

## Where `route` writes

| File | Change |
|---|---|
| `~/.config/omarchy/defaults/local-model` | What `omarchy agent` / Super+A opens. |
| `~/.pi/agent/model-alias.json` | `local` alias → `omarchy-local/<running>`; any other chain ending in `omarchy-local/*` is swapped to the running one. |
| `~/.omp/agent/models.yml` | The `omarchy-local` provider, regenerated from pi's `~/.pi/agent/extensions/omarchy-local.ts` — every installed model at its own port; the provider's own `baseUrl` is the running model's endpoint (omp rejects a provider without one). |
| `~/.omp/agent/config.yml` | `tiny`, `memory`, `commit` roles and every fallback line naming `omarchy-local/*` → the running model. |

Only changed files are rewritten, each with a `.bak-route` copy kept beside it.

## Commands

```sh
~/.config/omarchy/plugins/catmux.localrouter/switch            # interactive picker
~/.config/omarchy/plugins/catmux.localrouter/switch <recipe>   # no prompt
~/.config/omarchy/plugins/catmux.localrouter/switch --status   # print the running model
~/.config/omarchy/plugins/catmux.localrouter/route --no-launch # rewrite configs only
```

## Behaviour notes

- `route` refuses (exit 1, nothing changed) when no text model is running, or when two or more are running. A missing or half-written `status.json` also refuses rather than guessing.
- `switch` stops the running model first — a second model will not fit.
- A **running omp session** needs `/reload` (or a new session) to pick up rewritten config; omp does not watch its config files. pi and new `omarchy agent` launches pick it up immediately.
- Starting a model with `omarchy models start X` alone does not reroute; run `route` (or `switch X`) afterwards.
- `route`'s `config.yml` rewrite matches flat two-space YAML lines by regex. If that file is reformatted, omp may silently keep the old model — check with `grep omarchy-local ~/.omp/agent/config.yml`.
- The terminal that `switch` opens pauses with `Press Enter to close…` because foot has no `X-TerminalArgHold`; `xdg-terminal-exec --hold` is a no-op here. Non-terminal runs return immediately.
- The widget ignores image/video/music models (`kind != "text"`).

## Safety

`route` computes all four new files before writing any of them. If a step fails (bad JSON, unreadable pi extension, …), it exits 1 and changes not a single byte — including the `local-model` pin. Both scripts run under `set -euo pipefail`.

## Development

Run `./test.sh` before claiming a change works; enable the hook once with `git config core.hooksPath .githooks`. See [AGENTS.md](AGENTS.md).
