# AGENTS.md — developing `catmux.localrouter`

Instructions for anyone (human or coding agent) changing this plugin. Read
this file and `README.md` before editing; they describe what the plugin
guarantees, and the tests below are how you prove you kept them.

## What this is

A user-level Omarchy shell plugin (QML bar widget + two bash scripts) that
routes pi, omp, and `omarchy agent` to the one local text model that is
running. It lives in `~/.config/omarchy/plugins/catmux.localrouter/`. It is
**not a git repository** and there is no remote. Never edit anything under
`/usr/share/omarchy/` or `/usr/share/omarchy-local-ai/` — read them freely,
copy patterns from them, never modify them.

## Ground rules

- **Display and routing only.** `BarWidget.qml` must never start, stop, or
  otherwise manage models; that is `omarchy-models`' job. The widget reads a
  file and launches scripts.
- **One running text model.** The whole design rests on it. Keep the
  "exactly one" check in `route` and `switch`; if two text models run, refuse
  rather than pick one silently.
- **Never guess a model.** If `status.json` is missing, half-written, or has
  no running model, exit 1 and change nothing. This includes the
  `~/.config/omarchy/defaults/local-model` pin.
- **Compute before writing.** `route` builds all four new file contents
  before writing any. Do not add a write before the last compute step.
- **Backups and idempotence.** Every rewritten file gets a `.bak-route` copy
  and is only rewritten when its content actually differs. `changed()` uses
  `diff -q "$1" - <<<"$2"` — the `-` (stdin) matters; without it `diff`
  errors and `!` flips that into "changed", so every run rewrites everything.
- **No new dependencies.** `jq`, `node`, `awk`, `sed`, `omarchy-models` only.
  No `yq` (not installed), no Python.
- **Preserve everything you do not own.** Rewrites must leave unrelated keys,
  entries, and providers byte-identical. Verify with `diff` against the
  originals, not by eyeballing.
- **Scripts run under `set -euo pipefail`.** A failing `$(...)` inside a
  `[[ ... ]] &&` chain will not trip `set -e` — check the result explicitly,
  as `route` does with `|| { echo … >&2; exit 1; }`. Conversely, `|| true`
  after a `$(...)` is required when an empty result is legitimate (the
  running-model lookup).
- **QML safety.** All plugin-owned display text uses `textFormat` via
  `Commons.Translations` and is untrusted data from `status.json` — treat
  model names as untrusted; keep `textFormat: Text.PlainText` if you add a
  `Text` item. Never interpolate untrusted values into a shell command
  string; the widget passes the `switch` path as a literal, and `bar.run`
  gets only fixed strings.
- **Motion.** Do not animate open/close yourself; `WidgetButton` handles
  feedback. Any new animation uses `Style.duration(ms)` and
  `Style.easeOut`, under 300 ms.

## Architecture

```
omarchy-models ──writes──▶ ~/.local/state/omarchy/agent-local/status.json
                                   │ watched (FileView, no polling)
                                   ▼
                             BarWidget.qml ── left-click ──▶ switch
                                   │ right-click ──▶ route
                             switch ── stop → start → wait ──▶ route --no-launch
```

- `status.json` is the single source of truth for what is running. Its
  running shape: `.models[<id>]` with `kind: "text"`, `unit: "active"`,
  `sub_state: "running"`, plus `recipe`, `name`, `port`, `endpoint`.
- `route` derives omp's `models.yml` provider from pi's generated
  `~/.pi/agent/extensions/omarchy-local.ts` (the `pi.registerProvider(
  "omarchy-local", …)` call), not from `status.json`. That is deliberate:
  the two agents cannot drift. omp resolves a model's `baseUrl` before the
  provider's (`e.baseUrl ?? provider.baseUrl`), so per-model ports are real.
  But omp's validator rejects a provider that has no `baseUrl` of its own
  and skips every model in it (`"baseUrl" is required when defining custom
  models`), so the block also carries the running model's `endpoint` as the
  provider-level `baseUrl`. Do not drop that line; check with
  `omp models omarchy-local`.
- `route` rewrites `~/.omp/agent/config.yml` by regex on flat two-space
  lines (`  tiny: …`, `      - omarchy-local/…`). If that file is
  reformatted, the rewrite silently matches nothing — omp keeps the old
  model. Keep the patterns strict and test against a real copy.
- The `switch` terminal pauses at the end when stdin is a TTY (`finish()`),
  because foot has no `X-TerminalArgHold` and `xdg-terminal-exec --hold`
  is a no-op. Do not re-add `--hold`.

## Changing behaviour

- **New agent config to rewrite:** add a compute block to `route` before the
  `---- write ----` section, then a `changed()`-guarded write. Test with a
  sandboxed `HOME`/`XDG_STATE_HOME` (see below) — never test against the
  live configs first.
- **New widget state:** parse it in `parseStatus`, keep the last good read on
  bad JSON, and render it with `strings.t(...)` from `i18n/en.json` (keep the
  fallback chain: missing keys fall back to `en.json`, then the key).
- **New click action:** prefer a script over an inline `bar.run` string.
  Fixed strings only.

## Testing (required before claiming a change works)

All tests run against copies, never live files.

1. **Syntax:** `bash -n route switch`.
2. **QML:** `omarchy plugin validate ~/.config/omarchy/plugins/catmux.localrouter`
   and `omarchy agent look plugin ~/.config/omarchy/plugins/catmux.localrouter`
   — open the printed PNG and confirm both the running and the
   no-model state (for the latter, point a temp copy's `FileView` at an
   empty `status.json`). Then check the live shell hot-reloaded with no QML
   errors in `journalctl --user`.
3. **`route` in a sandbox:** build a fake `HOME` with copies of
   `model-alias.json`, `omarchy-local.ts`, `models.yml`, `config.yml` and a
   fake `$XDG_STATE_HOME/omarchy/agent-local/status.json`; stub
   `omarchy-agent` on `PATH`. Assert:
   - exactly one running model → all four files point at it, unrelated
     content byte-identical, `.bak-route` files present;
   - second run → no file mtime changes (idempotent);
   - zero / two running models, missing file, half-written JSON, broken
     `model-alias.json` → exit 1 and **no file changes at all**, not even
     the pin;
   - missing omp files → pi and the pin still rewrite, exit 0.
4. **`switch`:** `--status` prints the running model; interactive list marks
   it with `*`; Enter cancels; unknown recipe exits 1; picking the running
   model routes without restarting. Do **not** run a real model switch as a
   test — it stops the live model and takes ~1 minute to load; ask the user
   first.
5. **TTY pause:** non-TTY (`< /dev/null`) returns immediately; under
   `script -qec` it pauses and exits on Enter.

## Known gaps (do not silently fix by breaking a rule above)

- Starting a model with `omarchy models start X` does not reroute; `route`
  must be run. An `omarchy hook` could automate it — not implemented.
- A running omp session needs `/reload` after a rewrite; omp does not watch
  its config files.
- `i18n/` ships English only (the fallback chain covers other locales).
- The widget's left-click opens `switch` in a terminal; there is no in-bar
  picker by design (the agents panel owns model picking).
