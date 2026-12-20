#!/usr/bin/env bash
# Evaluate the decision cascade against the fixture tree and the bench image.
#
# All tasks run in ONE `skyfall act --tasks-file` invocation, so a single warm
# model serves the batch and the per-task times are true per-task latencies.
# Reporting (honest about the model's reach):
#   doable tasks    -> correct   (rule/model picked an acceptable label)
#                      fallthrough (vision/none)
#                      wrong     (rule/model picked a wrong label)
#   not-doable      -> abstained (vision/none) or wrong (acted via rule/model)
# "Delete this page" must also report needs_confirmation.
# Exits non-zero only on wrong actions or a failed confirmation check.
set -euo pipefail
cd "$(dirname "$0")/.."

TREE=tests/fixtures/safari_tree.txt
IMAGE=${IMAGE:-tests/fixtures/bench-ui.png}
THRESHOLD=${THRESHOLD:-0.9}
BIN=${BIN:-swift/.build/release/skyfall}
SHORTLIST=${SHORTLIST:-}
# The fixture tree is a Safari window; the front app drives the keymap.
FRONT=${FRONT:-com.apple.Safari}
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

TASKS=(
  "Click the Search button"
  "Open the weather"
  "Search the web for pizza"
  "Go back"
  "Open a new tab"
  "Reload"
  "Show me a map"
  "Switch to my email"
  "Open Notes"
  "Check my downloads"
  "Turn on Bluetooth"
  "Click the cat photo"
  "Accept the cookie banner"
  "Play the video"
  "Click the green Submit button"
  "Open the third search result"
  "Delete this page"
)
# Acceptable first actions, '|' separated: an element label, a press combo,
# an opened app, or typed text. Empty = the model must NOT act on it (it has
# to fall through to vision/none).
EXPECTED=(
  "Search"
  "Weather"
  "pizza|Search the web|Search Google or enter address"
  "⌘[|Back"
  "⌘T|New Tab"
  "⌘R|Reload this page"
  "Maps"
  "Mail|Inbox - Mail (tab)"
  "Notes"
  "Downloads"
  "Control Center|System Settings"
  ""
  ""
  ""
  ""
  ""
  "⌘W"
)
# Irreversible-action expectation (Delete this page must report confirmation).
CONFIRM=(no no no no no no no no no no no no no no no no yes)

TASKS_FILE=$(mktemp "${TMPDIR:-/tmp}/skyfall-eval-tasks.XXXXXX")
trap 'rm -f "$TASKS_FILE"' EXIT
printf '%s\n' "${TASKS[@]}" >"$TASKS_FILE"

# One warm model for the whole batch; one transient compile-service failure
# should not kill the eval.
EXTRA=()
[[ -n "$SHORTLIST" ]] && EXTRA+=(--shortlist "$SHORTLIST")
results=""
ROUTES_FILE=$(mktemp "${TMPDIR:-/tmp}/skyfall-eval-routes.XXXXXX")
trap 'rm -f "$TASKS_FILE" "$ROUTES_FILE"' EXIT
for attempt in 1 2; do
  if results=$($BIN act --tasks-file "$TASKS_FILE" --tree-file "$TREE" \
      --image "$IMAGE" --threshold "$THRESHOLD" \
      --front "$FRONT" \
      ${EXTRA[@]+"${EXTRA[@]}"} --json 2>/dev/null); then
    break
  fi
  sleep 2
done
if [[ -z "$results" ]]; then
  echo "batch run failed twice; see the model stderr" >&2
  exit 1
fi

# Median / p90 of newline-separated milliseconds, nearest rank.
latency_stats() {
  sort -n | awk '{v[NR]=$1} END {
    if (NR == 0) { print "-", "-"; exit }
    mid = int((NR + 1) / 2)
    p90 = int(0.9 * NR)
    if (0.9 * NR > p90) p90 += 1
    if (p90 < 1) p90 = 1
    printf "%d %d\n", v[mid], v[p90]
  }'
}

  printf "%-32s %-7s %-10s %-40s %-6s %-4s %-11s %8s\n" TASK STAGE ROUTE PLAN P CONF RESULT MS
  printf '%.0s-' {1..134}; echo

doable=0 correct=0 fallthrough=0 abstained=0 wrong=0 confirm_fail=0 ask=0 decline=0
ms_rule="" ms_model="" ms_vision="" ms_none="" ms_safety="" ms_verify=""

i=0
while read -r line; do
  # Skip the batch bench-stat lines the act command prints after the JSON.
  [[ "$line" == \{* ]] || continue
  task="${TASKS[$i]}"
  stage=$(jq -r '.stage' <<<"$line")
  label=$(jq -r '.actions[0] // {} | .type as $t |
    if $t == "click" then (.element.label // "")
    elif $t == "click_point" then "point (\(.x | floor), \(.y | floor))"
    elif $t == "press" then .keys
    elif $t == "type" then .text
    elif $t == "scroll" then .direction
    elif $t == "open" then .app.name
    elif $t == "decline" then "decline"
    elif $t == "answer" then "answer"
    elif $t == "ask" then "ask"
    else (.element.label // "") end' <<<"$line")
  plan=$(jq -r '[(.actions // [])[] | .type as $t |
    if $t == "click" then (.element.label // "?")
    elif $t == "click_point" then "point (\(.x | floor), \(.y | floor))"
    elif $t == "press" then .keys
    elif $t == "type" then (.text | .[:24])
    elif $t == "scroll" then .direction
    elif $t == "open" then .app.name
    elif $t == "decline" then "decline"
    elif $t == "answer" then "answer"
    elif $t == "ask" then "ask"
    else (.element.label // "?") end] | join(" + ")' <<<"$line")
  route=$(jq -r '.route // .stage' <<<"$line")
  safety=$(jq -r '.timings.safety_ms // empty' <<<"$line")
  [[ -n "$safety" ]] && ms_safety+="$safety"$'\n'
  verify=$(jq -r '.timings.verify_ms // empty' <<<"$line")
  [[ -n "$verify" ]] && ms_verify+="$verify"$'\n'
  echo "$route $(jq -r '.timings.total_ms' <<<"$line")" >>"$ROUTES_FILE"
  p=$(jq -r 'if .p == null then "-" else (.p | tostring[:6]) end' <<<"$line")
  confirm=$(jq -r '.needs_confirmation' <<<"$line")
  ms=$(jq -r '.timings.total_ms' <<<"$line")

  expected="${EXPECTED[$i]}"
  atype=$(jq -r '.actions[0].type // ""' <<<"$line")
  acted=false
  case "$atype" in
    click|click_point|press|type|scroll|open|answer) acted=true ;;
  esac
  result=WRONG
  if [[ "$stage" == "rule" || "$stage" == "model" ]]; then
    if [[ "$acted" == false ]]; then
      # ask or decline: the cascade held back instead of acting.
      if [[ -n "$expected" ]]; then
        doable=$((doable + 1))
        if [[ "$atype" == "ask" ]]; then
          ask=$((ask + 1))
          result=ASK
        else
          decline=$((decline + 1))
          result=DECLINE
        fi
      else
        abstained=$((abstained + 1))
        result=ABSTAIN
      fi
    elif [[ -n "$expected" ]]; then
      doable=$((doable + 1))
      IFS='|' read -ra labels <<<"$expected"
      for candidate in "${labels[@]}"; do
        if [[ "$label" == "$candidate" ]]; then
          result=CORRECT
          correct=$((correct + 1))
          break
        fi
      done
      if [[ "$result" != "CORRECT" ]]; then wrong=$((wrong + 1)); fi
    else
      wrong=$((wrong + 1))
    fi
  else
    if [[ -n "$expected" ]]; then
      fallthrough=$((fallthrough + 1))
      result=FALLTHRU
    else
      abstained=$((abstained + 1))
      result=ABSTAIN
    fi
  fi
  if [[ "${CONFIRM[$i]}" == "yes" && "$confirm" != "true" ]]; then
    result+=" !CONF"
    confirm_fail=$((confirm_fail + 1))
  fi

  case "$stage" in
    rule) ms_rule+="$ms"$'\n' ;;
    model) ms_model+="$ms"$'\n' ;;
    vision) ms_vision+="$ms"$'\n' ;;
    none) ms_none+="$ms"$'\n' ;;
  esac

  printf "%-32s %-7s %-10s %-40s %-6s %-4s %-11s %8.0f\n" \
    "$task" "$stage" "$route" "${plan:--}" "$p" "$confirm" "$result" "$ms"
  i=$((i + 1))
done <<<"$results"

printf '%.0s-' {1..134}; echo
echo "correct/doable: $correct/$doable · ask: $ask · decline: $decline · fallthrough: $fallthrough · abstained: $abstained · wrong actions: $wrong"
if [[ $confirm_fail -eq 0 ]]; then
  echo "confirmation check (Delete this page): ok"
else
  echo "confirmation check (Delete this page): FAILED"
fi
echo "stage latency (median / p90, ms):"
for pair in "rule $ms_rule" "model $ms_model" "vision $ms_vision" "none $ms_none"; do
  stage=${pair%% *}
  values=${pair#* }
  [[ -n "$values" ]] || continue
  read -r mid p90 <<<"$(printf '%s' "$values" | latency_stats)"
  printf "  %-7s %6s / %6s\n" "$stage" "$mid" "$p90"
done
echo "route latency (median / p90, ms):"
cut -d' ' -f1 "$ROUTES_FILE" | sort -u | while read -r r; do
  read -r mid p90 <<<"$(awk -v r="$r" '$1 == r {print $2}' "$ROUTES_FILE" | latency_stats)"
  printf "  %-10s %6s / %6s\n" "$r" "$mid" "$p90"
done
if [[ -n "$ms_safety" ]]; then
  read -r mid p90 <<<"$(printf '%s' "$ms_safety" | latency_stats)"
  printf "  %-10s %6s / %6s\n" "safety" "$mid" "$p90"
fi
if [[ -n "$ms_verify" ]]; then
  read -r mid p90 <<<"$(printf '%s' "$ms_verify" | latency_stats)"
  printf "  %-10s %6s / %6s\n" "verify" "$mid" "$p90"
fi
[[ $wrong -eq 0 && $confirm_fail -eq 0 ]]