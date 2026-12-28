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
# What was learned, for a reinstall: exported to the ROMs card when the
# module may write there (the folder other tools use, beside relatorios and
# retroarch-import), otherwise to its own folder, which the network share
# "config" shows (archr-launcher/module-data/ajuste-cpu). Import reads the
# newer of the two.
ROMS_FILE="${ARCHR_TUNE_ROMS:-/storage/roms}/ajuste-cpu/ajuste-cpu.json"
EXPORT="${ARCHR_MODULE_DATA:-$HOME}/ajuste-cpu.json"
# An export bigger than this is no export of this module (~600 bytes a game).
MAX_BYTES=1048576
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
# The same ids for many keys (one a line) in one process: "<id>\t<key>".
# POSIX cksum (CRC-32, polynomial 04C11DB7, the length appended), byte by
# byte. A fork of cksum per game would keep the daemon busy for seconds on
# a big import, and the launcher waits 1 s for an action.
game_ids() {
    LC_ALL=C awk 'BEGIN {
        for (i = 0; i < 256; i++) {
            ord[sprintf("%c", i)] = i
            r = lshift(i, 24)
            for (j = 0; j < 8; j++)
                r = and(and(r, 2147483648) ? xor(lshift(r, 1), 79764919) : lshift(r, 1), 4294967295)
            t[i] = r
        }
    }
    function step(c) { crc = and(xor(lshift(crc, 8), t[and(xor(rshift(crc, 24), c), 255)]), 4294967295) }
    {
        crc = 0
        n = length($0)
        for (i = 1; i <= n; i++) step(ord[substr($0, i, 1)])
        for (; n > 0; n = rshift(n, 8)) step(and(n, 255))
        printf "g%d\t%s\n", xor(crc, 4294967295), $0
    }'
}
notify() { # key [args as JSON]
    local args=${2:-'{}'}
    printf '{"jsonrpc":"2.0","method":"ui.notify","params":{"key":"%s","args":%s}}\n' "$1" "${args}"
}
# The game keys of an export, one a line, as tune.jq will take them (a key
# with a control character is no game key).
keys_of() {
    jq -R -s -r '(try fromjson catch null) | .games? | objects | limit(2000; .[] | objects | .key | strings
        | select(length <= 1024 and (test("[[:cntrl:]]") | not)))' "$1" 2>/dev/null
}

# The learned games to a file. Nothing learned yet exports nothing: an
# export made right after a reinstall would replace the good one.
export_data() {
    local file="${EXPORT}" doc=""
    mkdir -p "${ROMS_FILE%/*}" 2>/dev/null && [ -w "${ROMS_FILE%/*}" ] && file="${ROMS_FILE}"
    doc=$(jq -c --argjson opps "${OPPS}" --arg device "${ARCHR_DEVICE:-}" \
        'select(.games | length > 0) | {module: "ajuste-cpu", format: 1, version: "1.2.0",
          exported: (now | floor), device: $device, opps: $opps, games}' "${DATA}" 2>/dev/null)
    if [ -z "${doc}" ]; then
        notify "@notify.export_empty"
    elif printf '%s\n' "${doc}" >"${file}.tmp" 2>/dev/null && mv -f "${file}.tmp" "${file}"; then
        local where=data
        [ "${file}" = "${ROMS_FILE}" ] && where=roms
        notify "@notify.exported_${where}" "{\"n\":$(jq '.games | length' <<<"${doc}")}"
    else
        rm -f "${file}.tmp" 2>/dev/null
        notify "@notify.export_fail"
    fi
}

# An export back, merged by tune.jq. The file is checked here only for
# size; tune.jq takes it as text and never fails on what is in it.
import_data() {
    local file="" f size keys ids
    for f in "${ROMS_FILE}" "${EXPORT}"; do
        [ -f "${f}" ] && { [ -z "${file}" ] || [ "${f}" -nt "${file}" ]; } && file="${f}"
    done
    if [ -z "${file}" ]; then
        notify "@notify.import_none"
        return
    fi
    size=$(wc -c <"${file}" 2>/dev/null)
    if ! [[ "${size}" =~ ^[0-9]+$ ]] || [ "${size}" -gt "${MAX_BYTES}" ]; then
        notify "@notify.import_big"
        return
    fi
    keys=$(keys_of "${file}")
    ids=$(game_ids <<<"${keys}" 2>/dev/null)
    # Where awk is not the gawk of the image, one cksum a game.
    if [ -n "${keys}" ] && [ "${ids%%$'\t'*}" != "$(game_id "${keys%%$'\n'*}")" ]; then
        ids=$(while IFS= read -r k; do printf '%s\t%s\n' "$(game_id "${k}")" "${k}"; done <<<"${keys}")
    fi
    tune --rawfile imp "${file}" --arg ids "${ids}"
}

# The new state first, then the lines for the launcher.
tune() {
    {
        local state
        read -r state
        if [ "${state}" != null ] && [ -n "${state}" ]; then
            printf '%s\n' "${state}" >"${DATA}.tmp" && mv -f "${DATA}.tmp" "${DATA}"
            caps
        fi
        cat
    } < <(jq -c -n --slurpfile st "${DATA}" --argjson msg "${line}" --argjson opps "${OPPS}" \
        --arg item "${item}" --argjson full "${FULL}" --arg pend "${pend}" "$@" -f "${TUNE}")
}

handle() {
    local line=$1 id method name action item key gid system core game pend=""
    eval "$(jq -r '@sh "id=\(.id // "null") method=\(.method // "") name=\(.params.name // "") action=\(.params.action // "") item=\(.params.context.item // "") key=\(.params.game.game_key // .params.data.game.game_key // "") system=\(.params.game.system // "") core=\(.params.game.core // "") game=\(.params.game // null | tojson)"' <<<"${line}")" || return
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
        action.invoke)
            # Files to read or write: the answer first (the launcher waits
            # 1 s for it), then the work and its notice.
            case "${action}" in
                exportar | importar)
                    printf '{"jsonrpc":"2.0","id":%s,"result":{}}\n' "${id}"
                    if [ "${action}" = exportar ]; then export_data; else import_data; fi
                    return
                    ;;
            esac
            ;;
        event) [ "${name}" = game.ended ] || return ;;
        *)
            [ "${id}" = null ] || printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32601,"message":"%s"}}\n' "${id}" "${method}"
            return
            ;;
    esac
    if [ "${method}" = event ]; then
        [ -s "${LAUNCH}" ] && pend=$(<"${LAUNCH}")
        rm -f "${LAUNCH}"
    fi
    tune --arg imp "" --arg ids ""
}

while IFS= read -r line; do
    handle "${line}"
done
