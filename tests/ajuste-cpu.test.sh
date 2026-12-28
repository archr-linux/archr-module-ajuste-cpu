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


# Stages in the list (1.2.0): "Learning" while it looks for the ceiling,
# "1 of 3" and "2 of 3" for the steady sessions, then "Learned" with the
# ceiling below it.
ROOT=${DATA}
DATA=${ROOT}/stages
mkdir -p "${DATA}"
gid() { printf 'g%s' "$(printf %s "$1" | cksum | cut -d' ' -f1)"; }
item_of() { list | jq -c --arg id "$(gid "$1")" '.[] | select(.id == $id)'; }
session snes/st 50 0 0 >/dev/null # 1416 → 1008, still looking
echo "${OPPS}" | run >"${DATA}/last"
check "stage: looking for the ceiling is only Learning" '[ "$(item_of snes/st | jq -c "[.badge, .tone, .detail]")" = "[\"@badge.learning\",\"info\",null]" ]'
session snes/st 85 0 0 >/dev/null # steady at 1008
check "stage: one steady session is 1 of 3" '[ "$(list | jq -c --arg id "$(gid snes/st)" ".[] | select(.id == \$id) | .badge")" = "{\"key\":\"@badge.stage\",\"args\":{\"n\":1,\"of\":3}}" ]'
session snes/st 85 0 0 >/dev/null
check "stage: two are 2 of 3" '[ "$(list | jq -c --arg id "$(gid snes/st)" ".[] | select(.id == \$id) | .badge.args.n")" = 2 ]'
press detalhes "$(gid snes/st)" >/dev/null
check "stage: the detail header shows it too" '[ "$(grep "row:cabeca" "${DATA}/last" | jq -c ".params.items[0].badge.args")" = "{\"n\":2,\"of\":3}" ]'
session snes/st 85 0 0 >/dev/null
check "stage: three are Learned, the ceiling below" '[ "$(list | jq -c --arg id "$(gid snes/st)" ".[] | select(.id == \$id) | [.badge, .tone, .detail, .value]")" = "[\"@badge.learned\",\"good\",\"1008 MHz\",null]" ]'
session snes/st 97 10 0 >/dev/null
check "stage: a learned game at the limit stays Learned, a step up" '[ "$(game snes/st | jq -c "[.status, .cap]")" = "[\"learned\",1416000]" ]'
session snes/up 50 0 0 >/dev/null # 1416 → 1008
session snes/up 97 10 0 >/dev/null # at the limit: back to 1416, floor 1008
check "stage: a step up starts the count again" '[ "$(item_of snes/up | jq -r .badge)" = "@badge.learning" ]'
# The saving, when there is one, beside the ceiling.
jq --arg id "$(gid snes/st)" '.games[$id] |= (.cap = 1008000 | .hist["1008000"] += {ma: 300, man: 1} | .hist["1416000"] = {n: 1, busy: 50, limit: 0, ma: 400, man: 1})' \
  "${DATA}/games.json" >"${DATA}/g" && mv "${DATA}/g" "${DATA}/games.json"
echo "${OPPS}" | run >"${DATA}/last"
check "stage: Learned with the saving" '[ "$(item_of snes/st | jq -c .detail)" = "{\"key\":\"@detail.learned\",\"args\":{\"mhz\":\"1008 MHz\",\"pct\":25}}" ]'

# Export and import (1.2.0).
ROMS=${ROOT}/roms
mkdir -p "${ROMS}"
run() { ARCHR_MODULE_DATA=${DATA} ARCHR_MODULE_DIR=${MODULE} ARCHR_TUNE_ROMS=${ROMS} bash "${MODULE}/main.sh"; }
act() { # action; the module's lines in ${DATA}/last
  { echo "${OPPS}"; printf '{"jsonrpc":"2.0","id":3,"method":"action.invoke","params":{"action":"%s","context":{}}}\n' "$1"; } | run >"${DATA}/last"
}
said() { grep '"ui.notify"' "${DATA}/last" | tail -n 1 | jq -c '.params | [.key, .args]'; }
answered_first() { [ "$(grep -v '"row:' "${DATA}/last" | grep -v '"ready"' | head -n 1 | jq -c .)" = '{"jsonrpc":"2.0","id":3,"result":{}}' ]; }
FILE=${ROMS}/ajuste-cpu/ajuste-cpu.json
act exportar
check "export: answered before the file" answered_first
check "export: to the ROMs card when it can write there" '[ "$(said)" = "[\"@notify.exported_roms\",{\"n\":2}]" ] && [ "$(jq -r .module "${FILE}")" = ajuste-cpu ]'
check "export: the games as games.json has them" '[ "$(jq -S -c .games "${FILE}")" = "$(jq -S -c .games "${DATA}/games.json")" ] && [ "$(jq .format "${FILE}")" = 1 ]'
# Where the card is read only (the launcher today): the module's folder.
ROMS=/proc/no-such-dir act exportar
check "export: else to the module's folder" '[ "$(said)" = "[\"@notify.exported_data\",{\"n\":2}]" ] && [ "$(jq ".games | length" "${DATA}/ajuste-cpu.json")" = 2 ]'
rm -f "${DATA}/ajuste-cpu.json"

# A reinstall: an empty module, the file back on the card.
SRC=${DATA}
DATA=${ROOT}/fresh
mkdir -p "${DATA}"
act exportar
check "export: nothing learned exports nothing, the old file stays" '[ "$(said)" = "[\"@notify.export_empty\",{}]" ] && [ "$(jq ".games | length" "${FILE}")" = 2 ]'
act importar
check "import: answered before the file" answered_first
check "import: round trip" '[ "$(said)" = "[\"@notify.imported\",{\"added\":2,\"updated\":0,\"kept\":0,\"skipped\":0}]" ] && [ "$(jq -S -c .games "${DATA}/games.json")" = "$(jq -S -c .games "${SRC}/games.json")" ]'
check "import: the list shows them" '[ "$(list | jq -r ".[] | select(.id == \"$(gid snes/st)\") | .badge")" = "@badge.learned" ]'
reply=$( { echo "${OPPS}"; before snes/st; } | run)
check "import: the next launch has the learned ceiling" '[ "$(jq -r "select(.id == 2) | .result.changes.cpu_max_khz" <<<"${reply}")" = 1008000 ]'
cp "${DATA}/games.json" "${ROOT}/before"
act importar
check "import: the same file twice changes nothing" '[ "$(said | jq -c ".[1]")" = "{\"added\":0,\"updated\":0,\"kept\":2,\"skipped\":0}" ] && cmp -s "${DATA}/games.json" "${ROOT}/before"'

# The merge rule: by system and game key; the exported game only if it got
# further, or as far and changed later; the play time is the larger.
DATA=${ROOT}/merge
mkdir -p "${DATA}"
entry() { # key status sessions stable updated plays
  jq -c -n --arg k "$1" --arg st "$2" --argjson se "$3" --argjson sb "$4" --argjson up "$5" --argjson pl "$6" \
    '{cap: (if $st == "learned" then 816000 else 1008000 end), floor: null, stable: $sb, sessions: $se, hist: {"1008000": {n: 1, busy: 60, limit: 0, ma: 400, man: 1}},
      status: $st, name: ($k | split("/") | last), system: ($k | split("/") | first), key: $k, sysname: "Sys", core: "c",
      plays: $pl, played: ($pl * 300), updated: $up}'
}
doc() { # entries…
  local games="{}" e n=0
  for e in "$@"; do n=$((n + 1)); games=$(jq -c --argjson e "${e}" --arg id "g${n}" '. + {($id): $e}' <<<"${games}"); done
  jq -c -n --argjson g "${games}" '{module: "ajuste-cpu", format: 1, version: "1.2.0", exported: 1, games: $g}'
}
state() { # entries…
  local e out='{"games":{},"pending":null}'
  for e in "$@"; do out=$(jq -c --argjson e "${e}" --arg id "$(gid "$(jq -r .key <<<"${e}")")" '.games[$id] = $e' <<<"${out}"); done
  printf '%s\n' "${out}" >"${DATA}/games.json"
}
state "$(entry gba/learned-here learned 5 3 100 9)" "$(entry gba/learning-here learning 1 1 900 2)" \
  "$(entry gba/same learning 2 1 100 1)" "$(entry gba/newer-here learning 2 1 900 1)" "$(entry gba/nothing-here learning 0 0 900 4)"
doc "$(entry gba/learned-here learning 2 1 500 3)" "$(entry gba/learning-here learned 4 3 100 6)" \
  "$(entry gba/same learning 3 2 200 5)" "$(entry gba/newer-here learning 3 2 200 1)" "$(entry gba/nothing-here learning 1 0 100 1)" \
  "$(entry gba/new learned 3 3 100 3)" >"${FILE}"
act importar
check "merge: counts" '[ "$(said | jq -c ".[1]")" = "{\"added\":1,\"updated\":3,\"kept\":2,\"skipped\":0}" ]'
check "merge: learned here, learning there: kept" '[ "$(game gba/learned-here | jq -c "[.status, .sessions, .plays]")" = "[\"learned\",5,9]" ]'
check "merge: learning here, learned there: taken, the larger play time" '[ "$(game gba/learning-here | jq -c "[.status, .sessions, .plays, .played]")" = "[\"learned\",4,6,1800]" ]'
check "merge: as far, changed later there: taken" '[ "$(game gba/same | jq -c "[.stable, .plays]")" = "[2,5]" ]'
check "merge: as far, changed later here: kept" '[ "$(game gba/newer-here | jq -c "[.stable, .updated]")" = "[1,900]" ]'
check "merge: nothing counted here: taken, the larger play time" '[ "$(game gba/nothing-here | jq -c "[.sessions, .plays]")" = "[1,4]" ]'
check "merge: a new game, under the id the module gives its key" '[ "$(jq -r --arg id "$(gid gba/new)" ".games[\$id].status" "${DATA}/games.json")" = learned ]'
# The same key on another system is no match.
state "$(entry gba/x learning 0 0 0 0)"
doc "$(entry gba/x learned 3 3 1 1 | jq -c '.system = "gbc"')" >"${FILE}"
act importar
check "merge: same key, other system: skipped" '[ "$(said | jq -c ".[1]")" = "{\"added\":0,\"updated\":0,\"kept\":0,\"skipped\":1}" ] && [ "$(game gba/x | jq -r .status)" = learning ]'

# Bad files never break the module nor the list.
DATA=${ROOT}/bad
mkdir -p "${DATA}"
state "$(entry gba/keep learned 3 3 1 1)"
cp "${DATA}/games.json" "${ROOT}/before"
alive() { press detalhes "$(gid gba/keep)" >/dev/null; grep -q '"row:fatos"' "${DATA}/last" && cmp -s "${DATA}/games.json" "${ROOT}/before"; }
bad() { # name [notice]
  local want=${2:-@notify.import_bad}
  act importar
  check "bad file ($1): refused" '[ "$(said | jq -r ".[0]")" = "${want}" ]'
  check "bad file ($1): nothing changed, the module goes on" alive
}
rm -f "${FILE}" "${DATA}/ajuste-cpu.json"
act importar
check "import: no file" '[ "$(said)" = "[\"@notify.import_none\",{}]" ]'
printf 'not json {' >"${FILE}"; bad "not JSON"
head -c 4000 /dev/urandom >"${FILE}"; bad "binary"
doc "$(entry gba/a learned 3 3 1 1)" | head -c 120 >"${FILE}"; bad "cut short"
echo '{"module":"other","format":1,"games":{}}' >"${FILE}"; bad "another module"
doc "$(entry gba/a learned 3 3 1 1)" | jq -c '.format = 2' >"${FILE}"; bad "a newer format"
echo '{"module":"ajuste-cpu","format":1,"games":[1,2]}' >"${FILE}"; bad "games not an object"
echo '[]' >"${FILE}"; bad "a list"
{ printf '{"module":"ajuste-cpu","format":1,"games":{"g1":"'; head -c 1100000 /dev/zero | tr '\0' a; printf '"}}'; } >"${FILE}"
bad "over 1 MiB" "@notify.import_big"
jq -c -n '{module: "ajuste-cpu", format: 1, games: ([range(2001)] | map({key: "g\(.)", value: {}}) | from_entries)}' >"${FILE}"
bad "over 2000 games" "@notify.import_big"
# Bad games inside a good file: skipped one by one.
doc "$(entry gba/good learned 3 3 1 1)" "$(entry gba/other-cpu learned 3 3 1 1 | jq -c '.cap = 1512000')" \
  "$(entry gba/no-key learned 3 3 1 1 | jq -c 'del(.key)')" "$(entry 'gba/ctl' learned 3 3 1 1 | jq -c '.key = "gba/a\nb"')" \
  "$(entry tools/fm.sh learning 0 0 1 1 | jq -c '.core = ""')" "$(entry gba/odd learned 3 3 1 1 | jq -c '.status = "weird"')" \
  "$(entry gba/types learned 3 3 1 1 | jq -c '.sessions = "3"')" \
  "$(entry gba/stable learning 7 7 1 1)" \
  "$(entry gba/junk learned 3 3 1 1 | jq -c '.hist = {"x": 1, "816000": {"n": "a", "busy": 50}} | .name = 7 | .extra = "x" | .pinned = "yes"')" >"${FILE}"
act importar
check "bad games: skipped, the good ones in" '[ "$(said)" = "[\"@notify.imported_skip\",{\"added\":3,\"updated\":0,\"kept\":0,\"skipped\":6}]" ]'
check "bad games: a game rebuilt with only known fields" '[ "$(game gba/junk | jq -c "[.hist, .name, .extra, .pinned]")" = "[{\"816000\":{\"busy\":50}},\"junk\",null,null]" ]'
check "bad games: a learning game is at most 2 of 3" '[ "$(game gba/stable | jq .stable)" = 2 ]'
check "bad games: the list still comes" '[ "$(list | jq length)" = 4 ]'

[ "${FAILED}" = 0 ] || head -c 600 "${DATA}/last"

exit ${FAILED}
