# AGENTS.md — developing `catmux.localrouter`

Instructions for anyone (human or coding agent) changing this plugin.
Read this file and `README.md` before editing: they describe what the plugin guarantees, and `./test.sh` is how you prove you kept it.

## What this is

A user-level Omarchy shell plugin (QML bar widget + two bash scripts) that routes pi, omp, and `omarchy agent` to the one local text model that is running.
It lives in `~/.config/omarchy/plugins/catmux.localrouter/`, a git checkout: branch `main`, remote `origin` on GitHub.
Commit after `./test.sh` passes; the pre-commit hook runs it for you (see Testing).
Never edit anything under `/usr/share/omarchy/` or `/usr/share/omarchy-local-ai/` — read them freely, copy patterns from them, never modify them.

## Ground rules

- **Display and routing only.** `BarWidget.qml` must never start, stop, or otherwise manage models; that is `omarchy-models`' job. The widget reads a file and launches scripts.
- **One running text model.** The whole design rests on it: `route` and `switch` refuse when two run, rather than pick one silently.
- **Never guess a model.** If `status.json` is missing, half-written, or has no running model, exit 1 and change nothing, the `~/.config/omarchy/defaults/local-model` pin included.
- **Compute before writing.** `route` builds all four new file contents before writing any; a new compute block goes before the `---- write ----` section, never after it.
- **Backups and idempotence.** Every rewritten file gets a `.bak-route` copy and is rewritten only when its content differs; the `-` in `changed()`'s `diff` is load-bearing (see the comment there).
- **No new dependencies.** `jq`, `node`, `awk`, `sed`, `omarchy-models` only — no `yq` (not installed), no Python.
- **Preserve everything you do not own.** Rewrites must leave unrelated keys, entries, and providers byte-identical; verify with `diff` against the originals, not by eyeballing.
- **Scripts run under `set -euo pipefail`.** A failing `$(...)` inside a `[[ ... ]] &&` chain does not trip `set -e`, so check the result explicitly, as `route` does with `|| { echo … >&2; exit 1; }`; the reverse also holds: `|| true` after a `$(...)` is required when an empty result is legitimate (the running-model lookup).
- **QML safety.** Model names come from `status.json` and are untrusted: render plugin-owned text through `Commons.Translations` with `textFormat: Text.PlainText`, and never interpolate an untrusted value into a shell command string (the widget passes the `switch` path as a literal; `bar.run` gets only fixed strings).
- **Motion.** Do not animate open/close yourself; `WidgetButton` handles feedback. Any new animation uses `Style.duration(ms)` and `Style.easeOut`, under 300 ms.

## Architecture

```
omarchy-models ──writes──▶ ~/.local/state/omarchy/agent-local/status.json
                                   │ watched (FileView, no polling)
                                   ▼
                             BarWidget.qml ── left-click ──▶ switch
                                   │ right-click ──▶ route
                             switch ── stop → start → wait ──▶ route --no-launch
```

- `status.json` is the single source of truth for what is running. Its running shape: `.models[<id>]` with `kind: "text"`, `unit: "active"`, `sub_state: "running"`, plus `recipe`, `name`, `port`, `endpoint`.
- `route` derives omp's `models.yml` provider from pi's generated `~/.pi/agent/extensions/omarchy-local.ts` (the `pi.registerProvider("omarchy-local", …)` call), not from `status.json`. That is deliberate: the two agents cannot drift.
- omp resolves a model's `baseUrl` before the provider's (`e.baseUrl ?? provider.baseUrl`), so per-model ports are real. But its validator rejects a provider that has no `baseUrl` of its own and skips every model in it (`"baseUrl" is required when defining custom models`), so the block also carries the running model's `endpoint` as the provider-level `baseUrl`. Do not drop that line.
- **omp is a compiled binary, so don't grep it for its rules.** `omp models omarchy-local` is the read-only validator for `models.yml` and the judge `./test.sh` uses; read command help with `omp <cmd> --help`, not bare `omp --help`, which runs to several screens.
- omp checks `config.yml`'s fallback chains only at session start, and no read-only command reports them. `./test.sh` covers them transitively: omp lists the running model, and every `omarchy-local/` line in `config.yml` names it.
- `route` rewrites `~/.omp/agent/config.yml` by regex on flat two-space lines (`  tiny: …`, `      - omarchy-local/…`). If that file is reformatted, the rewrite silently matches nothing — omp keeps the old model. Keep the patterns strict and test against a real copy (`./test.sh` does).
- The `switch` terminal pauses at the end when stdin is a TTY (`finish()`), because foot has no `X-TerminalArgHold` and `xdg-terminal-exec --hold` is a no-op. Do not re-add `--hold`.

## Changing behaviour

- **New agent config to rewrite:** add a compute block to `route` before the `---- write ----` section, then a `changed()`-guarded write, then a case in `./test.sh`. Never test against the live configs first.
- **New widget state:** parse it in `parseStatus`, keep the last good read on bad JSON, and render it with `strings.t(...)` from `i18n/en.json` (keep the fallback chain: missing keys fall back to `en.json`, then the key).
- **New click action:** prefer a script over an inline `bar.run` string. Fixed strings only.

## Testing (required before claiming a change works)

Run `./test.sh` (about 20 seconds). It works on copies in a throwaway `HOME`: the live configs are read, never written.
It covers `bash -n`, the mechanical ground rules above, `omarchy plugin validate`, `route` end to end with omp itself as the judge of `models.yml`, every refusal, and the `switch` paths that return before any `omarchy-models` call.
`.githooks/pre-commit` runs it on every commit once enabled with `git config core.hooksPath .githooks`; `git commit --no-verify` bypasses it.
By hand, after a QML change: `omarchy agent look plugin ~/.config/omarchy/plugins/catmux.localrouter` — open the printed PNG and confirm both the running and the no-model state (for the latter, point a temp copy's `FileView` at an empty `status.json`) — then check the live shell hot-reloaded with no QML errors in `journalctl --user`.
Never run a real model switch as a test: it stops the live model and takes about a minute to load. Ask the user first.

## Known gaps (do not silently fix by breaking a rule above)

- Starting a model with `omarchy models start X` does not reroute; `route` must be run. An `omarchy hook` could automate it — not implemented.
- A running omp session needs `/reload` after a rewrite; omp does not watch its config files.
- `i18n/` ships English only (the fallback chain covers other locales).
- The widget's left-click opens `switch` in a terminal; there is no in-bar picker by design (the agents panel owns model picking).
