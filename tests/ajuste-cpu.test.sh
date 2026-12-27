#!/bin/bash
# Host test of the ajuste-cpu module (bash + jq): how it learns from the
# measurements the launcher hands it, and what it sends.
#   bash tests/ajuste-cpu.test.sh
set -u
MODULE=$(cd "$(dirname "$0")/.." && pwd)
DATA=$(mktemp -d)
trap 'rm -rf "${DATA}"' EXIT
FAILED=0
check() {
  if eval "$2"; then echo "ok $1"; else echo "FAIL $1"; FAILED=1; fi
}
OPPS='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"cpu":{"opps":[408000,816000,1008000,1416000]}}}'
run() { ARCHR_MODULE_DATA=${DATA} ARCHR_MODULE_DIR=${MODULE} bash "${MODULE}/main.sh"; }
before() { # game key [core]
  printf '{"jsonrpc":"2.0","id":2,"method":"launch.before","params":{"game":{"system":"%s","game_key":"%s","name":"%s","system_name":"Sys","emulator":"retroarch","core":"%s"}}}\n' \
    "${1%%/*}" "$1" "${1##*/}" "${2-core}"
}
# game key, kHz, p95, seconds at the limit, idle seconds [, extra perf fields]
ended() {
  printf '{"jsonrpc":"2.0","method":"event","params":{"name":"game.ended","data":{"game":{"game_key":"%s"},"seconds":600,"perf":{"cpu_max_khz":%s,"seconds":%s,"busy_p95":%s,"limit_seconds":%s,"idle_seconds":%s,"current_ma":400%s}}}}\n' \
    "$1" "$2" "${SECONDS_MEASURED:-150}" "$3" "$4" "$5" "${6:-}"
}
# One launch and its measurement; prints the ceiling the module chose.
session() { # game key, p95, limit seconds, idle seconds [, extra perf fields]
  local reply cap
  reply=$( { echo "${OPPS}"; before "$1"; } | run)
  cap=$(jq -r 'select(.id == 2) | .result.changes.cpu_max_khz // 1416000' <<<"${reply}")
  { echo "${OPPS}"; ended "$1" "${cap}" "$2" "$3" "$4" "${5:-}"; } | run >"${DATA}/last"
  echo "${cap}"
}
game() { jq -c --arg k "$1" '.games[] | select(.key == $k)' "${DATA}/games.json"; }
facts() { grep '"row:fatos"' "${DATA}/last" | tail -n 1 | jq -c '.params.items'; }

# Clear room: down one step a session.
check "starts at the top" '[ "$(session snes/a 50 0 0)" = 1416000 ]'
check "then one step down" '[ "$(session snes/a 50 0 0)" = 1008000 ]'
# One lone second at the limit in 150 (a loading) still leaves clear room.
session snes/z 70 1 0 >/dev/null
check "a lone second at the limit: one step down" '[ "$(game snes/z | jq .cap)" = 1008000 ]'
# A paused game (idle most of the time) is no evidence: the ceiling stays.
session snes/a 10 0 120 >/dev/null
check "an idle session does not count" '[ "$(game snes/a | jq .sessions)" = 2 ] && [ "$(game snes/a | jq .cap)" = 816000 ]'
check "an idle session is played time all the same" '[ "$(game snes/a | jq -c "[.plays, .played, .last]")" = "[3,1800,\"idle\"]" ]'
# Busy but not at the limit: no room to go down; steady sessions learn it.
for _ in 1 2 3; do session snes/a 85 0 0 >/dev/null; done
check "no clear room: stays and learns" '[ "$(game snes/a | jq -r .status)" = learned ] && [ "$(game snes/a | jq .cap)" = 816000 ]'
# At the limit: one step up.
session snes/a 97 10 0 >/dev/null
check "at the limit: one step up" '[ "$(game snes/a | jq .cap)" = 1008000 ] && [ "$(game snes/a | jq .floor)" = 816000 ]'
# At the limit at the top: one session can be a burst; two leave it out.
session snes/b 97 40 0 >/dev/null
check "slow at the top once: still learning" '[ "$(game snes/b | jq -r .status)" = learning ]'
session snes/b 97 40 0 >/dev/null
check "slow at the top twice: left out" '[ "$(game snes/b | jq -r .status)" = out ]'
check "heavy systems are left out" '[ "$(session n64/c 50 0 0)" = 1416000 ] && [ "$(game n64/c | jq -r .status)" = out ]'

# Sessions that do not count still show in the play time.
SECONDS_MEASURED=40 session gb/short 50 0 0 >/dev/null
check "a short session: played, not counted" '[ "$(game gb/short | jq -c "[.sessions, .plays, .last, .cap]")" = "[0,1,\"short\",1416000]" ]'
# A light game: half its seconds under 20 % is no pause, it is the game.
SECONDS_MEASURED=300 session gb/light 30 0 180 >/dev/null
check "a light game counts (180 of 300 s under 20 %)" '[ "$(game gb/light | jq -c "[.sessions, .cap]")" = "[1,1008000]" ]'
# No measure (the probe did not run): played only.
{ echo "${OPPS}"; before gb/nop; } | run >/dev/null
{ echo "${OPPS}"; printf '{"jsonrpc":"2.0","method":"event","params":{"name":"game.ended","data":{"game":{"game_key":"gb/nop"},"seconds":300}}}\n'; } | run >/dev/null
check "no measure: played, not counted" '[ "$(game gb/nop | jq -c "[.sessions, .plays, .played, .last]")" = "[0,1,300,\"unmeasured\"]" ]'

# The launch is written down at once, with no program started, so the
# launcher's shutdown 500 ms after the answer never loses it.
rm -f "${DATA}/launch"
{ echo "${OPPS}"; before gbc/race; echo '{"jsonrpc":"2.0","id":9,"method":"shutdown","params":{}}'; } | run >/dev/null
check "launch.before writes the launch down" '[ "$(jq -r .game.game_key "${DATA}/launch")" = gbc/race ]'
check "launch.before leaves games.json alone" '[ -z "$(game gbc/race)" ]'
{ echo "${OPPS}"; ended gbc/race 1416000 50 0 0; } | run >/dev/null
check "game.ended learns from it" '[ "$(game gbc/race | jq -c "[.sessions, .cap]")" = "[1,1008000]" ] && [ ! -e "${DATA}/launch" ]'
# Another game's end does not count for this launch.
{ echo "${OPPS}"; before gbc/race; } | run >/dev/null
{ echo "${OPPS}"; ended gbc/other 1008000 50 0 0; } | run >/dev/null
check "another game's end is not this launch" '[ "$(game gbc/race | jq .sessions)" = 1 ] && [ -z "$(game gbc/other)" ]'

# No emulated game: never capped, never listed.
reply=$( { echo "${OPPS}"; before tools/FileManager.sh ""; } | run)
check "a tool is allowed as it is" '[ "$(jq -r "select(.id == 2) | .result.decision" <<<"${reply}")" = allow ]'
{ echo "${OPPS}"; ended tools/FileManager.sh 1416000 50 0 0; } | run >/dev/null
check "a tool is not listed" '[ -z "$(game tools/FileManager.sh)" ]'
{ echo "${OPPS}"; before music/song.mp3 archplayer; } | run >/dev/null
{ echo "${OPPS}"; ended music/song.mp3 1416000 50 0 0; } | run >/dev/null
check "the music player is not listed" '[ -z "$(game music/song.mp3)" ]'
# A File Manager 1.0.0 listed leaves the list.
FM="g$(printf %s tools/fm.sh | cksum | cut -d' ' -f1)"
jq --arg id "${FM}" '.games[$id] = {cap: 1416000, floor: null, stable: 0, sessions: 0, hist: {}, status: "learning", name: "File Manager", system: "tools", key: "tools/fm.sh", sysname: "tools", core: ""}' \
  "${DATA}/games.json" >"${DATA}/g" && mv "${DATA}/g" "${DATA}/games.json"
echo "${OPPS}" | run >/dev/null
check "a tool of 1.0.0 leaves the list" '[ -z "$(game tools/fm.sh)" ] && [ -n "$(game snes/a)" ]'

# Fast-forward: never a step up, a floor or a game left out.
session gba/ff 50 0 0 >/dev/null # 1416 → 1008
before_ff=$(game gba/ff | jq -c '[.cap, .floor, .stable, .sessions, .hist]')
session gba/ff 100 60 0 ',"fastforward":true' >/dev/null
check "fast-forward without the seconds left out: the session is dropped" \
  '[ "$(game gba/ff | jq -c "[.cap, .floor, .stable, .sessions, .hist]")" = "${before_ff}" ] && [ "$(game gba/ff | jq -r .last)" = fastforward ]'
session gba/ff 97 3 0 ',"fastforward_seconds":40' >/dev/null
check "fast-forward left out but at the limit: dropped" '[ "$(game gba/ff | jq -c "[.cap, .floor, .stable, .sessions, .hist]")" = "${before_ff}" ]'
session gba/ff 40 0 0 ',"fastforward_seconds":40' >/dev/null
check "fast-forward left out, clear room: counts" '[ "$(game gba/ff | jq -c "[.cap, .sessions]")" = "[816000,2]" ]'
check "fast-forward sessions are played time" '[ "$(game gba/ff | jq .plays)" = 4 ]'

# Relearn: starts over at the top and learns again.
GID=$(game gba/ff | jq -r '.key' | { read -r k; printf 'g%s' "$(printf %s "$k" | cksum | cut -d' ' -f1)"; })
{ echo "${OPPS}"; printf '{"jsonrpc":"2.0","id":3,"method":"action.invoke","params":{"action":"reaprender","context":{"item":"%s"}}}\n' "${GID}"; } | run >/dev/null
check "relearn: back to the top" '[ "$(game gba/ff | jq -c "[.cap, .floor, .sessions, .status, .plays]")" = "[1416000,null,0,\"learning\",4]" ]'
check "relearn: a session at the top" '[ "$(session gba/ff 50 0 0)" = 1416000 ]'
check "relearn: and it learns again" '[ "$(session gba/ff 50 0 0)" = 1008000 ] && [ "$(game gba/ff | jq .sessions)" = 2 ]'
# Relearn of a game left out after two slow sessions at the top.
GID=$(printf 'g%s' "$(printf %s snes/b | cksum | cut -d' ' -f1)")
{ echo "${OPPS}"; printf '{"jsonrpc":"2.0","id":3,"method":"action.invoke","params":{"action":"reaprender","context":{"item":"%s"}}}\n' "${GID}"; } | run >/dev/null
session snes/b 97 40 0 >/dev/null
check "relearn of a game left out: one slow session does not leave it out again" '[ "$(game snes/b | jq -r .status)" = learning ]'

# The details: sessions counted of all, play time, the last session.
GID=$(printf 'g%s' "$(printf %s snes/a | cksum | cut -d' ' -f1)")
{ echo "${OPPS}"; printf '{"jsonrpc":"2.0","id":3,"method":"action.invoke","params":{"action":"detalhes","context":{"item":"%s"}}}\n' "${GID}"; } | run >"${DATA}/last"
check "details: counted of all" '[ "$(facts | jq -c ".[] | select(.title == \"@fact.sessions\") | .value.args")" = "{\"n\":6,\"of\":7}" ]'
check "details: play time" '[ "$(facts | jq -c ".[] | select(.title == \"@fact.played\") | .value")" = "{\"key\":\"@fact.hours\",\"args\":{\"h\":1,\"m\":10}}" ]'
check "details: the last session" '[ "$(facts | jq -r ".[] | select(.title == \"@fact.last\") | .value")" = "@last.counted" ]'

# Pages: 18 games a page, with the next and previous pages as items.
for n in $(seq 1 41); do session "gba/g$(printf %02d "${n}")" 50 0 0 >/dev/null; done
list() { grep '"row:jogos"' "${DATA}/last" | tail -n 1 | jq -c '.params.items'; }
press() { # action, item; prints what the module said on stderr
  # shellcheck disable=SC2069 # stderr to the caller, stdout to the file
  { echo "${OPPS}"; printf '{"jsonrpc":"2.0","id":3,"method":"action.invoke","params":{"action":"%s","context":{"item":"%s"}}}\n' "$1" "$2"; } |
    run 2>&1 >"${DATA}/last"
}
N=$(jq '.games | length' "${DATA}/games.json")
check "games: ${N}" '[ "${N}" -gt 36 ]'
check "page 1: 18 games and the next page" '[ "$(list | jq length)" = 19 ] && [ "$(list | jq -r ".[18].id")" = pagina-seguinte ] && [ "$(list | jq ".[18].title.args.n")" = $((N - 18)) ]'
check "learning ones first" '[ "$(list | jq -r ".[0].badge")" = "@badge.learning" ]'
check "page items do not open the detail page" '[ "$(list | jq ".[18].open")" = false ] && [ "$(list | jq -r ".[18].action")" = pagina ]'
press pagina pagina-seguinte
check "page 2: back, 18 games, next" '[ "$(list | jq length)" = 20 ] && [ "$(list | jq -r ".[0].id")" = pagina-anterior ]'
press pagina pagina-anterior
check "back to page 1" '[ "$(list | jq -r ".[0].id")" != pagina-anterior ] && [ "$(list | jq length)" = 19 ]'

# A games.json of 1.0.0 ("speed", no "busy" nor "limit"), with its pending
# launch in the state.
OLD="g$(printf %s psx/old | cksum | cut -d' ' -f1)"
printf '{"games":{"%s":{"cap":816000,"floor":null,"stable":1,"sessions":2,"status":"learning","name":"Old","system":"psx","key":"psx/old","sysname":"PlayStation","core":"x","hist":{"1416000":{"n":1,"speed":100,"ma":44,"man":1},"816000":{"n":1,"speed":100,"ma":30,"man":1}}}},"pending":{"id":"%s","key":"psx/old"}}\n' "${OLD}" "${OLD}" >"${DATA}/games.json"
rm -f "${DATA}/launch"
# shellcheck disable=SC2034 # read by check's eval
problems=$(press detalhes "${OLD}")
check "old data: the details still come" '[ -z "${problems}" ] && grep -q "row:fatos" "${DATA}/last"'
check "old data: no bar without occupancy" '[ "$(grep "row:barras" "${DATA}/last" | jq ".params.items | length")" = 0 ]'
check "old data: sessions of all from the counted" '[ "$(facts | jq -c ".[] | select(.title == \"@fact.sessions\") | .value.args")" = "{\"n\":2,\"of\":2}" ]'
{ echo "${OPPS}"; ended psx/old 816000 60 0 0; } | run >/dev/null
check "old data: the launch 1.0.0 kept still counts" '[ "$(game psx/old | jq ".hist[\"816000\"] | [.n, .busy] | join(\",\")" -r)" = "1,60" ] && [ "$(jq .pending "${DATA}/games.json")" = null ]'
session psx/old 60 0 0 >/dev/null
check "old data: the next session goes on" '[ "$(game psx/old | jq -c "[.sessions, .hist[\"408000\"].n]")" = "[4,1]" ]'

[ "${FAILED}" = 0 ] || head -c 600 "${DATA}/last"

exit ${FAILED}
