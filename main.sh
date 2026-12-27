#!/bin/bash
# Automatic CPU tuning (archr-launcher module, API 3). Before each game it
# chooses the CPU ceiling it is learning for that game; after the game the
# launcher hands it what archr-perf-probe measured, and tune.jq moves the
# ceiling: one step down after an active session with clear room on the
# CPU, one step up after one at the CPU's limit (a heuristic of occupancy,
# not a frame count). Only the CPU's ceiling of that launch; never the GPU
# or memory.
DATA="${ARCHR_MODULE_DATA:-$HOME}/games.json"
# "<game id> <kHz>" of each game the module caps: launch.before answers
# from it at once (the launcher waits 300 ms at most).
CAPS="${ARCHR_MODULE_DATA:-$HOME}/caps"
# The launch under way, {"id", "game"}: written at launch.before with no
# program started (the launcher shuts the module down 500 ms after it
# answers, and kills it then; jq over games.json took ~450 ms at 600 MHz
# on an R36S, so 1.0.0 lost the launch, and the session, now and then).
# game.ended learns from it.
LAUNCH="${ARCHR_MODULE_DATA:-$HOME}/launch"
TUNE="${ARCHR_MODULE_DIR:-$(dirname "$0")}/tune.jq"
OPPS='[]'
TOP=0
FULL=0
read -r FULL 2>/dev/null </sys/class/power_supply/battery/charge_full
[[ "${FULL}" =~ ^[0-9]+$ ]] || FULL=0
[ -s "${DATA}" ] || echo '{"games":{},"pending":null}' >"${DATA}"

caps() {
    jq -r '.games | to_entries[] | select(.value.status != "out" and (.value.pinned | not))
        | "\(.key) \(.value.cap)"' "${DATA}" >"${CAPS}.tmp" && mv -f "${CAPS}.tmp" "${CAPS}"
}
# The ceiling of a game, when it is one of this CPU's and below the top.
cap_of() {
    local cap
    cap=$(awk -v g="$1" '$1 == g { print $2 }' "${CAPS}" 2>/dev/null)
    [[ "${cap}" =~ ^[0-9]+$ ]] && [ "${cap}" -lt "${TOP}" ] &&
        [[ ",${OPPS:1:-1}," == *",${cap},"* ]] && echo "${cap}"
}

# Each game is known by a short id: the launcher limits item ids to 40
# characters and a game key is a path.
game_id() { printf 'g%s' "$(printf '%s' "$1" | cksum | cut -d' ' -f1)"; }

handle() {
    local line=$1 id method name item key gid system core game
    eval "$(jq -r '@sh "id=\(.id // "null") method=\(.method // "") name=\(.params.name // "") item=\(.params.context.item // "") key=\(.params.game.game_key // .params.data.game.game_key // "") system=\(.params.game.system // "") core=\(.params.game.core // "") game=\(.params.game // null | tojson)"' <<<"${line}")" || return
    case "${method}" in
        initialize)
            OPPS=$(jq -c '.params.cpu.opps // [] | sort' <<<"${line}")
            TOP=$(jq '.[-1] // 0' <<<"${OPPS}")
            caps
            ;;
        shutdown)
            printf '{"jsonrpc":"2.0","id":%s,"result":{}}\n' "${id}"
            exit 0
            ;;
        launch.before)
            # Only builtins from here to the answer and the launch written
            # down. No emulated game (a tool such as the File Manager, a
            # media player, a stream: no core) is neither capped nor learned.
            gid=""
            [ -n "${key}" ] && gid=$(game_id "${key}")
            local cap=""
            case "${system}" in tools | mplayer | music | moonlight) core="" ;; esac
            [ -n "${core}" ] && [ -n "${gid}" ] && cap=$(cap_of "${gid}")
            if [ -n "${cap}" ]; then
                printf '{"jsonrpc":"2.0","id":%s,"result":{"decision":"modify","changes":{"cpu_max_khz":%s}}}\n' "${id}" "${cap}"
            else
                printf '{"jsonrpc":"2.0","id":%s,"result":{"decision":"allow"}}\n' "${id}"
            fi
            if [ -n "${core}" ] && [ -n "${gid}" ]; then
                printf '{"id":"%s","game":%s}\n' "${gid}" "${game}" >"${LAUNCH}"
            else
                : >"${LAUNCH}"
            fi
            return
            ;;
        action.invoke) ;;
        event) [ "${name}" = game.ended ] || return ;;
        *)
            [ "${id}" = null ] || printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32601,"message":"%s"}}\n' "${id}" "${method}"
            return
            ;;
    esac
    local pend=""
    if [ "${method}" = event ]; then
        [ -s "${LAUNCH}" ] && pend=$(<"${LAUNCH}")
        rm -f "${LAUNCH}"
    fi
    # The new state first, then the lines for the launcher.
    {
        local state
        read -r state
        if [ "${state}" != null ] && [ -n "${state}" ]; then
            printf '%s\n' "${state}" >"${DATA}.tmp" && mv -f "${DATA}.tmp" "${DATA}"
            caps
        fi
        cat
    } < <(jq -c -n --slurpfile st "${DATA}" --argjson msg "${line}" --argjson opps "${OPPS}" \
        --arg item "${item}" --argjson full "${FULL}" --arg pend "${pend}" -f "${TUNE}")
}

while IFS= read -r line; do
    handle "${line}"
done
