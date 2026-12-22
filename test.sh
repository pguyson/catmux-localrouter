#!/bin/bash
# The checks AGENTS.md requires, run by hand and by .githooks/pre-commit.
# Everything runs on copies in a throwaway HOME: live configs are read, never
# written. Needs the plugin's own prerequisites (jq, node, omp, omarchy) and a
# status.json with two or more text models set up. Takes about 20 seconds.
set -uo pipefail

PLUGIN=$(dirname "$(readlink -f "$0")")
LIVE_HOME=$HOME
L=$LIVE_HOME/.local/state/omarchy/agent-local/status.json
for f in "$L" "$LIVE_HOME/.pi/agent/model-alias.json" "$LIVE_HOME/.pi/agent/extensions/omarchy-local.ts"; do
  [[ -e $f ]] || { echo "missing $f: this machine is not set up for the plugin" >&2; exit 1; }
done
for c in jq node omp omarchy; do command -v "$c" >/dev/null || { echo "$c not found" >&2; exit 1; }; done

# The sandbox always runs the first text model, whatever is live: the test
# must pass with no model loaded (a pre-commit hook cannot depend on that).
mapfile -t TEXTS < <(jq -r '.models | to_entries[] | select(.value.kind == "text") | "\(.key)\t\(.value.endpoint)"' "$L")
(( ${#TEXTS[@]} >= 2 )) && [[ -n ${TEXTS[0]#*$'\t'} ]] || { echo "status.json needs two text models with endpoints" >&2; exit 1; }
RECIPE=${TEXTS[0]%%$'\t'*}; EP=${TEXTS[0]#*$'\t'}; OTHER=${TEXTS[1]%%$'\t'*}

SB=$(mktemp -d "${TMPDIR:-/tmp}/router-test.XXXXXX")
S=$SB/.local/state/omarchy/agent-local/status.json
fails=0
ok()  { echo "  PASS  $1"; }
bad() { echo "  FAIL  $1${2:+ — $2}"; fails=$((fails+1)); }

build() { # fresh sandbox from live copies, with exactly $RECIPE running
  rm -rf "$SB"
  mkdir -p "$SB"/{bin,.config/omarchy/defaults,.config/omarchy/plugins,.pi/agent/extensions,.omp/agent,.local/state/omarchy/agent-local}
  cp -p "$LIVE_HOME/.pi/agent/model-alias.json" "$SB/.pi/agent/"
  cp -p "$LIVE_HOME/.pi/agent/extensions/omarchy-local.ts" "$SB/.pi/agent/extensions/"
  cp -p "$LIVE_HOME/.omp/agent/models.yml" "$LIVE_HOME/.omp/agent/config.yml" "$SB/.omp/agent/" 2>/dev/null
  # switch calls route at its installed path, and may call omarchy-models: a
  # stub that only logs makes the latter visible, and harmless.
  ln -s "$PLUGIN" "$SB/.config/omarchy/plugins/catmux.localrouter"
  printf '#!/bin/bash\necho "$*" >>"%s/omarchy-models.log"\nexit 1\n' "$SB" >"$SB/bin/omarchy-models"
  printf '#!/bin/bash\necho "$*" >>"%s/launch.log"\n' "$SB" >"$SB/bin/omarchy-agent"
  chmod +x "$SB/bin/"*
  jq --arg r "$RECIPE" '.models |= with_entries(.value.unit = "inactive" | .value.sub_state = "dead")
                         | .models[$r].unit = "active" | .models[$r].sub_state = "running"' "$L" >"$S"
}
env_sb() { HOME=$SB XDG_STATE_HOME=$SB/.local/state PATH="$SB/bin:$PATH" "$@"; }
# omp is the judge of the models.yml route generates.
verdict() { HOME=$SB XDG_CONFIG_HOME=$SB/.xdg/config XDG_DATA_HOME=$SB/.xdg/data XDG_STATE_HOME=$SB/.xdg/state XDG_CACHE_HOME=$SB/.xdg/cache timeout 90 omp models omarchy-local --no-extensions 2>&1; }
fp() { # name mtime size sha of every file route may write (+ .bak-route)
  for f in "$SB/.config/omarchy/defaults/local-model" "$SB/.pi/agent/model-alias.json" "$SB/.omp/agent/models.yml" \
           "$SB/.omp/agent/config.yml" "$S" "$SB"/.omp/agent/*.bak-route "$SB"/.pi/agent/*.bak-route; do
    [[ -e $f ]] && { stat -c '%n %Y %s' "$f"; sha256sum "$f" | cut -d' ' -f1; }
  done
}
running='[.models[]|select(.kind=="text" and .unit=="active" and .sub_state=="running")]|length'
refuse() { # name, setup (eval'd; rewrites the sandbox), precondition (eval'd; must succeed)
  local name=$1 out rc f0 f1; build; eval "$2"; f0=$(fp)
  if ! eval "$3" >/dev/null 2>&1; then bad "$name → PRECONDITION NOT MET, case invalid"; return; fi
  # Plain assignments: `local out=$(…)` would mask route's exit status.
  out=$(env_sb "$PLUGIN/route" --no-launch 2>&1); rc=$?; f1=$(fp)
  [[ $rc == 1 && "$f0" == "$f1" ]] && ok "$name → exit 1, zero changes" || bad "$name" "rc=$rc changed=$([[ $f0 != "$f1" ]] && echo yes || echo no) out=$(tail -1 <<<"$out")"
}
text_plain() { # exits 1 when a `Text { … }` block lacks textFormat: Text.PlainText
  awk '
    /(^|[^A-Za-z.])Text[[:space:]]*\{/ { intext = 1; depth = 0; plain = 0 }
    intext && /textFormat:[[:space:]]*Text\.PlainText/ { plain = 1 }
    intext { depth += gsub(/\{/, "{"); depth -= gsub(/\}/, "}")
             if (depth <= 0) { if (!plain) { print FILENAME ":" NR ": Text block without textFormat: Text.PlainText"; bad = 1 }; intext = 0 } }
    END { exit bad }' "$@"
}

echo "== 1. lint: syntax and the mechanical ground rules"
bash -n "$PLUGIN/route" "$PLUGIN/switch" && ok "bash -n route switch" || bad "bash -n route switch"
for s in route switch; do grep -q '^set -euo pipefail' "$PLUGIN/$s" && ok "$s runs under set -euo pipefail" || bad "$s: missing set -euo pipefail"; done
out=$(grep -nE '^[[:space:]]*[^#].*(^|[^A-Za-z_])(yq|python[0-9.]*)([^A-Za-z_]|$)' "$PLUGIN/route" "$PLUGIN/switch" || true)
[[ -z $out ]] && ok "no yq or python in route switch" || bad "route/switch use yq or python" "$out"
text_plain <(printf 'Text { text: name; textFormat: Text.PlainText }\nStyledText {}\n') 2>/dev/null && ok "QML Text check passes a plain block" || bad "QML Text check rejects a plain block"
text_plain <(printf 'Item {\n  Text { text: name }\n}\n') 2>/dev/null && bad "QML Text check misses a block without PlainText" || ok "QML Text check fails an unformatted block"
text_plain "$PLUGIN/BarWidget.qml" && ok "BarWidget.qml: every Text block is Text.PlainText" || bad "BarWidget.qml has a Text block without textFormat: Text.PlainText"
omarchy plugin validate "$PLUGIN" >/dev/null 2>&1 && ok "omarchy plugin validate" || bad "omarchy plugin validate"

echo "== 2. route in a sandbox"
build; cp -p "$SB/.omp/agent/models.yml" "$SB/before-models.yml"; cp -p "$SB/.omp/agent/config.yml" "$SB/before-config.yml"
out=$(env_sb "$PLUGIN/route" --no-launch 2>&1); rc=$?
[[ $rc == 0 ]] && ok "exit 0" || bad "route exit 0" "rc=$rc $out"
[[ $out == "$RECIPE" ]] && ok "prints the recipe" || bad "prints recipe" "$out"
M=$SB/.omp/agent/models.yml
[[ $(grep -c '^    baseUrl: '"$EP"'$' "$M") == 1 ]] && ok "provider-level baseUrl = running endpoint (omp requires one)" || bad "provider baseUrl" "$(grep -n 'baseUrl' "$M")"
[[ $(awk '/^  omarchy-local:/{f=1;next} f&&/^  [^ ]/{f=0} f' "$M" | grep -c '^    baseUrl:') == 1 ]] && ok "exactly one provider-level baseUrl in the block" || bad "provider baseUrl count"
diff <(grep '^        baseUrl:' "$SB/before-models.yml") <(grep '^        baseUrl:' "$M") >/dev/null && ok "per-model baseUrls unchanged (every model at its own port)" || bad "per-model baseUrls changed"
diff <(awk '/^  omarchy-local:/{skip=1} skip&&/^  [^ ]/&&!/omarchy-local:/{skip=0} !skip' "$SB/before-models.yml") \
     <(awk '/^  omarchy-local:/{skip=1} skip&&/^  [^ ]/&&!/omarchy-local:/{skip=0} !skip' "$M") >/dev/null && ok "everything outside the omarchy-local block byte-identical" || bad "unrelated models.yml content changed"
C=$SB/.omp/agent/config.yml
! grep -q 'omarchy-local/' <(grep -v "$RECIPE" "$C") && ok "config.yml: every omarchy-local ref is the running model" || bad "config.yml refs" "$(grep -n omarchy-local "$C")"
diff <(grep -v 'omarchy-local/' "$SB/before-config.yml") <(grep -v 'omarchy-local/' "$C") >/dev/null && ok "config.yml: unrelated lines byte-identical" || bad "config.yml unrelated lines changed"
jq -e --arg m "omarchy-local/$RECIPE" '.local == [$m]' "$SB/.pi/agent/model-alias.json" >/dev/null && ok "pi local alias" || bad "pi local alias"
[[ $(cat "$SB/.config/omarchy/defaults/local-model" 2>/dev/null) == "$RECIPE" ]] && ok "local-model pin" || bad "pin"
[[ -f $M.bak-route ]] && cmp -s "$M.bak-route" "$SB/before-models.yml" && ok "models.yml.bak-route = previous content" || bad "bak-route"
[[ ! -e $SB/launch.log ]] && ok "--no-launch did not launch" || bad "launched under --no-launch"
out=$(verdict)
! grep -qi 'validation failed\|is required\|^Warning' <<<"$out" && ok "omp: no validation error" || bad "omp validation" "$out"
grep -q -- "$RECIPE" <<<"$out" && ok "omp lists the running model under omarchy-local" || bad "omp listing" "$out"
# Fallback chains are only checked at session start, which no test may start;
# transitively: omp knows every model config.yml names.
for id in $(grep -oE 'omarchy-local/[^[:space:]]+' "$C" | sort -u | sed 's|^omarchy-local/||'); do
  grep -q -- "$id" <<<"$out" && ok "omp knows the model config.yml references: $id" || bad "config.yml references a model omp does not list" "$id"
done

before=$(fp); out=$(env_sb "$PLUGIN/route" --no-launch 2>&1); rc=$?; after=$(fp)
[[ $rc == 0 && "$before" == "$after" ]] && ok "second run: no file touched (idempotent)" || bad "rerun" "rc=$rc"

echo "== 3. refusals: exit 1 and not one byte changed (the pin and .bak-route included)"
refuse "zero running"     "jq '(.models[].sub_state)=\"dead\"' \$S >\$S.new && mv \$S.new \$S"                                        "jq -e '$running==0' \$S"
refuse "two running"      "jq '.models[\"$OTHER\"] |= (.unit=\"active\" | .sub_state=\"running\")' \$S >\$S.new && mv \$S.new \$S"   "jq -e '$running==2' \$S"
refuse "missing status.json"   "rm \$S"                                                                                               "[[ ! -e \$S ]]"
refuse "half-written JSON"     "printf '%s' '{\"models\": {\"x\": {\"kind\": \"text\", \"rec' >\$S"                                   "[[ \$(wc -c <\$S) -gt 0 ]]"
refuse "broken alias json"     "printf '%s' '{not json' >\$SB/.pi/agent/model-alias.json"                                            "[[ \$(cat \$SB/.pi/agent/model-alias.json) == '{not json' ]]"
refuse "running entry has no endpoint" "jq --arg r '$RECIPE' '.models[\$r].endpoint=null' \$S >\$S.new && mv \$S.new \$S"         "jq -e --arg r '$RECIPE' '($running==1) and (.models[\$r].endpoint==null)' \$S"

echo "== 4. missing omp files: pin and pi still rewrite, exit 0"
build; rm -rf "$SB/.omp"; out=$(env_sb "$PLUGIN/route" --no-launch 2>&1); rc=$?
[[ $rc == 0 ]] && ok "exit 0" || bad "exit 0 without omp files" "rc=$rc $out"
[[ $(cat "$SB/.config/omarchy/defaults/local-model" 2>/dev/null) == "$RECIPE" && -f "$SB/.pi/agent/model-alias.json" ]] && ok "pin + pi alias written" || bad "pin/pi"
[[ ! -e "$SB/.omp" ]] && ok "no omp files created" || bad "omp files created"

echo "== 5. route without --no-launch execs omarchy-agent --local-model <recipe>"
build; env_sb "$PLUGIN/route" >/dev/null; [[ $(cat "$SB/launch.log" 2>/dev/null) == "--local-model $RECIPE" ]] && ok "launch args" || bad "launch args" "$(cat "$SB/launch.log" 2>&1)"

echo "== 6. switch: only the paths that return before any omarchy-models call"
build
out=$(env_sb "$PLUGIN/switch" --status 2>&1); rc=$?
[[ $rc == 0 && $out == "running: $RECIPE" ]] && ok "--status prints the running model" || bad "--status" "rc=$rc $out"
out=$(printf '\n' | env_sb "$PLUGIN/switch" 2>&1); rc=$?
[[ $rc == 0 && $out == *Cancelled* ]] && ok "interactive list: Enter cancels, exit 0" || bad "list cancel" "rc=$rc $out"
grep -qE "^ *\* +[0-9]+\) $RECIPE" <<<"$out" && ok "interactive list marks the running model with *" || bad "list marker" "$(grep "$RECIPE" <<<"$out")"
out=$(env_sb "$PLUGIN/switch" no-such-model 2>&1); rc=$?
[[ $rc == 1 && $out == *"Unknown model"* ]] && ok "unknown recipe exits 1" || bad "unknown recipe" "rc=$rc $out"
out=$(env_sb "$PLUGIN/switch" "$RECIPE" </dev/null 2>&1); rc=$?
[[ $rc == 0 && $out == *"already running"* ]] && ok "picking the running model routes without restarting" || bad "running pick" "rc=$rc $out"
[[ $out != *"Press Enter"* ]] && ok "non-TTY run does not pause" || bad "paused without a TTY"
[[ ! -e $SB/omarchy-models.log ]] && ok "omarchy-models was never called" || bad "switch called omarchy-models" "$(cat "$SB/omarchy-models.log")"
out=$(printf '\n' | env_sb timeout 60 script -qec "$PLUGIN/switch $RECIPE" /dev/null 2>&1); rc=$?
[[ $rc == 0 && $out == *"Press Enter"* ]] && ok "TTY run pauses and exits on Enter" || bad "TTY pause" "rc=$rc"
[[ ! -e $SB/omarchy-models.log ]] && ok "omarchy-models still never called" || bad "switch called omarchy-models" "$(cat "$SB/omarchy-models.log")"

rm -rf "$SB"
echo; [[ $fails == 0 ]] && echo "ALL PASS" || echo "$fails FAILED"
exit $((fails > 0))
