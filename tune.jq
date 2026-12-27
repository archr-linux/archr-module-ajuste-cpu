# The module's logic, one launcher message at a time. In: $st[0] (the
# state), $msg, $opps (the CPU's ceilings, kHz, lowest first), $item (the
# item an action is about), $full (battery µAh), $pend (the launch main.sh
# wrote down at launch.before, as text: {"id", "game"}, or ""). Out: the
# new state (or null), then one line per launcher message. launch.before
# never comes here: main.sh answers it and writes the launch down at once,
# before the launcher's 500 ms to shut the module down run out.

# Sessions with fewer active seconds than this do not count (the probe
# skips the first 30 s, so about two minutes of play).
def least: ($ENV.ARCHR_TUNE_MIN // "90" | tonumber);
# A heuristic of CPU occupancy, not a frame count: a second the emulator's
# busiest thread spends above `limit` (%) could not keep the pace; a session
# whose p95 stays under `headroom`, with under 1 % of its time at the limit
# (a lone second of loading), had clear room to spare.
def limit: 92;
def headroom: 75;
# Systems that need the most this CPU has.
def heavy: IN("n64", "psp", "dreamcast", "saturn");
def stable_sessions: 3;
# Sessions at the limit with the highest ceiling before a game is left out:
# one can be a loading, a burst or an unseen fast-forward.
def out_sessions: 2;
# What is no emulated game: no core (a program the catalog starts, such as
# the File Manager), a media player or a stream (main.sh skips the same).
def not_a_game: (.core // "") == "" or (.system | IN("tools", "mplayer", "music", "moonlight"));

def top: $opps | last // 0;
def mhz: "\(. / 1000 | floor) MHz";
def below($c): [$opps[] | select(. < $c)] | last;
def above($c): [$opps[] | select(. > $c)] | first;
# Averages of one ceiling's sessions: p95 occupancy, % of time at the limit.
# Sessions of version 1.0.0 (a "speed" field, no "busy" nor "limit") have
# no occupancy: they show nothing and the next session starts them over.
def busy($h): if ($h.n // 0) > 0 and $h.busy != null then ($h.busy / $h.n | round) else null end;
def at_limit($h): if ($h.n // 0) > 0 and $h.limit != null then ($h.limit / $h.n | round) else null end;
def current($h): if ($h.man // 0) > 0 then $h.ma / $h.man else null end;
# Battery saved at the game's ceiling against the highest one, in %.
def saving:
  (current(.hist[.cap | tostring])) as $c
  | (current(.hist[top | tostring])) as $m
  | if $c != null and $m != null and $m > 0 and .cap < top
    then ((1 - $c / $m) * 100 | round) else null end;
def minutes:
  (current(.hist[.cap | tostring])) as $c
  | (current(.hist[top | tostring])) as $m
  | if $c != null and $m != null and $c > 0 and $m > 0 and $full > 0 and .cap < top
    then ($full / 1000 * 60 / $c - $full / 1000 * 60 / $m | round) else null end;
def minus: if . > 0 then "−\(.)%" else "0%" end;
# Seconds as hours and minutes.
def played: (. / 60 | floor) as $m
  | if $m >= 60 then {key: "@fact.hours", args: {h: ($m / 60 | floor), m: ($m % 60)}}
    else {key: "@fact.min", args: {m: $m}} end;
def out: .status == "out" or .pinned == true;
# Learning first, then the ones left out, then the learned.
def order: if out then 1 elif .status == "learned" then 2 else 0 end;
# Games on one page of the list: the launcher takes 20 items an update,
# two of them for the previous and next pages.
def per_page: 18;

def reply($result): {jsonrpc: "2.0", id: $msg.id, result: $result};
def update($target; $fields): {jsonrpc: "2.0", method: "ui.update", params: ({target: $target} + $fields)};

def item($id):
  . as $g
  | {id: $id, title: .name, action: "detalhes"}
  + if out then {
      subtitle: {key: (if .pinned then "@sub.pinned" else "@sub.out" end), args: {system: .sysname}},
      badge: "@badge.out", tone: "muted",
      detail: {key: "@detail.always", args: {mhz: (top | mhz)}}
    } elif .status == "learned" then {
      subtitle: {key: "@sub.learned", args: {system: .sysname, n: .sessions}},
      value: (.cap | mhz),
      detail: ($g | saving | if . == null or . <= 0 then "" else {key: "@detail.saving", args: {pct: .}} end)
    } else {
      subtitle: {key: "@sub.testing", args: {system: .sysname, mhz: (.cap | mhz)}},
      badge: "@badge.learning", tone: "info",
      detail: {key: "@detail.session", args: {n: ([.stable + 1, stable_sessions] | min), of: stable_sessions}}
    } end;

def page:
  (.page // 0) as $page
  | .games as $games
  | [$games | to_entries[] | select(.value.status == "learned" and (.value.pinned | not)) | .value] as $learned
  | [$learned[] | saving | select(. != null)] as $savings
  | update("row:resumo"; {items: [
      {title: "@stat.saving", value: (if $savings == [] then "—" else ($savings | add / length | round | minus) end),
       subtitle: "@stat.saving_sub", tone: (if $savings == [] then "plain" else "good" end)},
      {title: "@stat.learned", value: ($learned | length | tostring), subtitle: "@stat.learned_sub"},
      {title: "@stat.learning", value: ([$games[] | select(.status == "learning" and (.pinned | not))] | length | tostring),
       subtitle: {key: "@stat.learning_sub", args: {n: stable_sessions}}}
    ]}),
    update("row:jogos"; {items: (
      [$games | to_entries | sort_by((.value | order), .value.name)[] | .key as $id | .value | item($id)]
      | if . == [] then [{title: "@empty", subtitle: "@empty_sub"}] else
        length as $n | (((($n - 1) / per_page) | floor) as $last | [[$page, $last] | min, 0] | max) as $p
        | ($p * per_page) as $from
        | (if $p > 0 then [{id: "pagina-anterior", title: "@prev", subtitle: {key: "@prev_sub", args: {n: $from}},
            action: "pagina", open: false}] else [] end)
          + .[$from:$from + per_page]
          + (if $n > $from + per_page then [{id: "pagina-seguinte", title: {key: "@more", args: {n: ($n - $from - per_page)}},
            subtitle: "@more_sub", action: "pagina", open: false}] else [] end)
        end)});

def detail($id):
  .games[$id] as $g
  | if $g == null then empty else
    update("row:cabeca"; {items: [{
      id: $id, title: $g.name,
      subtitle: {key: "@sub.core", args: {system: $g.sysname, core: $g.core}},
      badge: (if $g | out then "@badge.out" elif $g.status == "learned" then "@badge.learned" else "@badge.learning" end),
      tone: (if $g | out then "muted" elif $g.status == "learned" then "good" else "info" end),
      game: {system: $g.system, game_key: $g.key}
    }]}),
    update("row:barras"; {items: [$g.hist | to_entries | sort_by(.key | tonumber) | .[] | (.key | tonumber) as $khz
      | busy(.value) as $busy | select($busy != null) | {
        title: ($khz | mhz), value: "\($busy)%", progress: $busy,
        tone: (if $busy >= limit or ($g.floor != null and $khz <= $g.floor) then "bad" elif $khz == $g.cap then "info" else "plain" end)
      }]}),
    update("row:fatos"; {items: ([
      {title: (if $g.status == "learned" then "@fact.cap" else "@fact.testing" end), value: ($g.cap | mhz)},
      {title: "@fact.sessions", value: {key: "@fact.counted", args: {n: $g.sessions, of: ([$g.plays // 0, $g.sessions] | max)}}},
      (($g.played // 0) | if . > 0 then {title: "@fact.played", value: played} else empty end),
      ($g.last | if . == null then empty else {title: "@fact.last", value: "@last.\(.)",
        tone: (if . == "counted" then "plain" else "muted" end)} end),
      (at_limit($g.hist[$g.cap | tostring]) | if . == null then empty else {title: "@fact.limit", value: "\(.)%"} end),
      ($g | saving | if . == null then empty else {title: "@fact.saving", value: minus, tone: "good"} end),
      ($g | minutes | if . == null or . <= 0 then empty else {title: "@fact.battery", value: {key: "@fact.minutes", args: {n: .}}} end)
    ])})
  end;

# A game as the launcher names it, with what is already known about it.
# `plays` and `played` (every session, counted or not, and its seconds)
# came in 1.1.0: older games start from their counted sessions.
def known($id; $game):
  (.games[$id] // {cap: top, floor: null, stable: 0, sessions: 0, hist: {},
    status: (if ($game.system | heavy) then "out" else "learning" end)})
  + {name: $game.name, system: $game.system, key: $game.game_key,
     sysname: ($game.system_name // $game.system), core: ($game.core // $game.emulator // "")}
  | .plays //= .sessions | .played //= 0
  | .cap as $c | if ($opps | index($c)) == null then .cap = top else . end;

# Why a session does not count, or "counted". Long enough with the emulator
# active (the probe's seconds under 20 %, a pause or a menu, aside), and
# active for at least a quarter of it. A fast-forward makes the emulator
# run flat out: its seconds say nothing about the game. The probe leaves
# them out and says how many (`fastforward_seconds`); what it did keep
# counts, unless it reached the limit (the second the fast-forward ended
# in may be in it). `fastforward: true`, without the seconds left out,
# drops the whole session.
def verdict($perf):
  if $perf == null or ($perf.seconds | type) != "number" or ($opps | index($perf.cpu_max_khz)) == null then "unmeasured"
  elif $perf.fastforward == true then "fastforward"
  elif $perf.seconds - ($perf.idle_seconds // 0) < least then
    (if $perf.seconds >= least then "idle" else "short" end)
  elif ($perf.idle_seconds // 0) * 4 > $perf.seconds * 3 then "idle"
  elif ($perf.fastforward_seconds // 0) > 0 and ($perf.busy_p95 >= limit or $perf.limit_seconds >= 2) then "fastforward"
  else "counted" end;
# One measured session at ceiling $cap: down a step only with clear room to
# spare, up a step after a slow one; three steady sessions make it learned.
def learn($perf):
  ($perf.cpu_max_khz) as $cap
  | ($perf.busy_p95 >= limit or $perf.limit_seconds >= 2) as $lost
  | ($perf.busy_p95 < headroom and $perf.limit_seconds * 100 < $perf.seconds) as $room
  | .sessions += 1
  | .hist[$cap | tostring] |= ((. // {} | if .busy == null then {n: 0, busy: 0, limit: 0, ma: 0, man: 0} else . end)
      | .n += 1 | .busy += $perf.busy_p95 | .limit += ($perf.limit_seconds * 100 / $perf.seconds)
      | if $perf.current_ma != null then .ma += $perf.current_ma | .man += 1 else . end)
  | if out then .
    elif $lost and $cap >= top and .status != "learned" then
      .over = ((.over // 0) + 1) | .stable = 0 | if .over >= out_sessions then .status = "out" else . end
    elif $lost then .floor = $cap | .cap = (above($cap) // top) | (if .status == "learned" then . else .stable = 0 end)
    else .over = 0 | (below($cap)) as $next
      | if $room and .status != "learned" and $next != null and (.floor == null or $next > .floor)
        then .cap = $next | .stable = 0
        else .stable += 1 | if .stable >= stable_sessions then .status = "learned" else . end end
    end;

$st[0] as $s
| ($msg.params // {}) as $p
| ($pend | try fromjson catch null) as $pd
| if $msg.method == "initialize" then
    # Games of 1.0.0 that were never games (the File Manager): out of the list.
    ($s | .games |= with_entries(select((.value | not_a_game | not) or (.value.sessions // 0) > 0))) as $n
    | (if $n == $s then null else $n end), reply({ready: true}), ($n | page)
  elif $msg.method == "event" then
    $p.data as $d
    # The launch main.sh wrote down; else the one 1.0.0 kept in the state.
    | (if $pd != null and ($pd.id | type) == "string" and $pd.game.game_key != null then $pd
       elif $s.pending != null and $s.games[$s.pending.id] != null then
         {id: $s.pending.id, game: ($s.games[$s.pending.id] | {system, game_key: .key, name, system_name: .sysname, core})}
       else null end) as $l
    | if $l != null and $l.game.game_key == $d.game.game_key and ($l.game | {system, core} | not_a_game | not) then
        verdict($d.perf) as $why
        # The session's length as the launcher saw it (the probe's when the
        # clock jumped).
        | (if ($d.seconds | type) == "number" and $d.seconds > 0 and $d.seconds < 86400 then $d.seconds
           else (($d.perf.seconds // 0) + 30) end) as $secs
        | ($s | .games[$l.id] = (known($l.id; $l.game)
            | .plays += 1 | .played += $secs | .last = $why
            | if $why == "counted" then learn($d.perf) else . end)
          | .pending = null) as $n
        | $n, ($n | page)
      else ($s | .pending = null), ($s | page) end
  elif $msg.method == "action.invoke" then
    if $p.action == "reaprender" and $s.games[$item] != null then
      ($s | .games[$item] |= (.cap = top | .floor = null | .stable = 0 | .over = 0 | .sessions = 0 | .hist = {}
        | .pinned = false | del(.last)
        | .status = (if (.system | heavy) then "out" else "learning" end))) as $n
      | $n, reply({}), ($n | page, detail($item)),
        {jsonrpc: "2.0", method: "ui.notify", params: {key: "@notify.relearn", args: {name: $n.games[$item].name}}}
    elif $p.action == "maximo" and $s.games[$item] != null then
      ($s | .games[$item].pinned = (.games[$item].pinned | not)) as $n
      | $n, reply({}), ($n | page, detail($item)),
        {jsonrpc: "2.0", method: "ui.notify", params: {key: (if $n.games[$item].pinned then "@notify.max" else "@notify.auto" end),
          args: {name: $n.games[$item].name}}}
    elif $p.action == "pagina" then
      ($s | .page = ((.page // 0) + (if $item == "pagina-anterior" then -1 else 1 end) | [., 0] | max)) as $n
      | $n, reply({}), ($n | page)
    elif $p.action == "detalhes" then
      null, reply({}), ($s | detail($item))
    else null, reply({}) end
  else null end
