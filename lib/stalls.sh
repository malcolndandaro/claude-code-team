#!/usr/bin/env bash
# lib/stalls.sh — sub_stalls for team.sh: find Bash tool calls blocked on a child that does nothing.
# Sourced by team.sh after its helpers (set -euo pipefail is already on). Functions only; no
# top-level side effects. Read-only: it never signals a process; the lead decides what to kill.
#
# Why: a Bash tool command can hang forever on a child idle on input (a pager, `ls` aliased to
# `eza` in the user's zsh, a heredoc `cat` with no end marker), and the agent waits on it with no
# timeout. `team.sh status` only sees "no status line for 10 minutes"; this names the process.
#
# How a teammate's claude process is found: spawn starts it as `claude --session-id <sid>` (or
# `claude --resume <sid>`) and records <sid> in registry col 10, so the process whose argv carries
# that flag and id is the teammate. That works the same in cmux and ArcaTerm, needs no terminal
# query and no env reading (macOS hides other processes' env). A wrapper shell whose argv also
# carries the id (cmux's --command) only adds the same descendants again; shells are deduplicated.
# `--self`: the caller's claude is the parent of its outermost ancestor Bash tool shell.
#
# What counts as a Bash tool shell: Claude Code runs each command as
# `<shell> -c source ~/.claude/shell-snapshots/snapshot-*.sh ... eval '<cmd>'`, so a descendant
# whose argv contains `shell-snapshots`. Background subagents run inside their parent's claude
# process, so their shells are found too.
#
# A hit: in a tool shell, a child whose current leaf (following the youngest child down) has run
# >= --min minutes, is not `sleep` (a deliberate wait), and whose whole subtree neither gained CPU
# time nor was in state R across two ps samples TEAM_STALLS_SAMPLE seconds apart (default 3).
# A shell with no child at all is checked the same way (blocked in a builtin such as `read`).

# One sorted ps snapshot: "pid ppid etime time stat command", the command untruncated.
_sl_ps() { ps -A -ww -o pid=,ppid=,etime=,time=,stat=,command= 2>/dev/null | sort -n; }

# "<seconds>" of a ps etime ([[dd-]hh:]mm:ss).
_sl_awk_lib='
function secs(e,   d, n, p, i, s) {
  d = 0
  if (index(e, "-")) { d = substr(e, 1, index(e, "-") - 1); e = substr(e, index(e, "-") + 1) }
  n = split(e, p, ":"); s = 0
  for (i = 1; i <= n; i++) s = s * 60 + p[i]
  return d * 86400 + s
}
function load(   c) {
  pid = $1; ppid = $2; et[pid] = $3; tm[pid] = $4; st[pid] = $5; par[pid] = ppid
  c = $0; sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]*/, "", c)
  cmd[pid] = c; kids[ppid] = kids[ppid] " " pid
}
'

# Candidates from ps snapshot $1 under roots $2 ("<label>\t<pid>" lines):
#   <label> TAB <shell> TAB <top child> TAB <leaf> TAB <leaf etime> TAB <leaf command>
# $3 = min seconds, $4 = space-separated pids to skip (the caller's own ancestors).
_sl_candidates() {
  SL_ROOTS=$2 awk -v min="$3" -v skip=" $4 " "$_sl_awk_lib"'
  function walk(p, label,   k, n, i) {
    if ((p in seen)) return
    seen[p] = 1
    if (index(cmd[p], "shell-snapshots") && !index(skip, " " p " ")) { shell(p, label); return }
    n = split(kids[p], k, " ")
    for (i = 1; i <= n; i++) walk(k[i], label)
  }
  function youngest(p,   k, n, i, best) {
    n = split(kids[p], k, " "); best = ""
    for (i = 1; i <= n; i++) if (best == "" || secs(et[k[i]]) < secs(et[best])) best = k[i]
    return best
  }
  function shell(s, label,   k, n, i, leaf, y) {
    n = split(kids[s], k, " ")
    if (n == 0) { k[1] = s; n = 1 }
    for (i = 1; i <= n; i++) {
      leaf = k[i]
      while ((y = youngest(leaf)) != "") leaf = y
      if (secs(et[leaf]) < min) continue
      if (cmd[leaf] ~ /^([^ ]*\/)?sleep( |$)/) continue
      print label "\t" s "\t" k[i] "\t" leaf "\t" et[leaf] "\t" cmd[leaf]
    }
  }
  { load() }
  END {
    n = split(ENVIRON["SL_ROOTS"], r, "\n")
    for (j = 1; j <= n; j++) { split(r[j], f, "\t"); if (f[2] != "" && (f[2] in cmd)) walk(f[2], f[1]) }
  }' <<<"$1"
}

# "<pid> <signature> <busy>" per top pid in $2 (space-separated) from ps snapshot $1: the signature is
# every pid:cputime of its subtree in pid order ("gone" when the pid is not there); busy 1 when one
# of them is in state R.
_sl_sig() {
  awk -v tops="$2" "$_sl_awk_lib"'
  function sig(p,   k, n, i, s) {
    if (st[p] ~ /^R/) busy = 1
    s = p ":" tm[p]
    n = split(kids[p], k, " ")
    for (i = 1; i <= n; i++) s = s "," sig(k[i])
    return s
  }
  { load() }
  END {
    n = split(tops, t, " ")
    for (j = 1; j <= n; j++) {
      busy = 0
      if (t[j] in cmd) s = sig(t[j]); else s = "gone"
      print t[j], s, busy
    }
  }' <<<"$1"
}

# The pids from $1 up to init, in snapshot $2 (the caller's own chain: never reported as stalled).
_sl_chain() {
  awk -v p="$1" "$_sl_awk_lib"'{ load() }
  END { while (p != "" && p > 1 && !(p in done)) { done[p] = 1; printf "%s ", p; p = par[p] } }' <<<"$2"
}

# The caller's claude process, or nothing: the parent of the outermost Bash tool shell above $1
# (a subshell forked by the tool shell keeps its argv, so the nearest match can be one of those).
_sl_self() {
  awk -v p="$1" "$_sl_awk_lib"'{ load() }
  END { while (p != "" && p > 1 && (p in par)) {
      if (index(cmd[p], "shell-snapshots") && !index(cmd[par[p]], "shell-snapshots")) { print par[p]; exit }
      p = par[p] } }' <<<"$2"
}

# "1h48m" / "7m" from a ps etime.
_sl_human() {
  awk -v e="$1" "$_sl_awk_lib"'BEGIN { s = secs(e); h = int(s / 3600); m = int((s % 3600) / 60)
    if (h > 0) printf "%dh%02dm\n", h, m; else printf "%dm\n", m }'
}

sub_stalls() {
  local usage="usage: team.sh stalls [--min N] [--self] [<team>]" min=5 self= team=
  while [ $# -gt 0 ]; do
    case $1 in
      --min) min=${2:-}; shift; [ $# -eq 0 ] || shift ;;
      --min=*) min=${1#--min=}; shift ;;
      --self) self=1; shift ;;
      -*) echo "$usage" >&2; return 2 ;;
      *) [ -z "$team" ] || { echo "$usage" >&2; return 2; }; team=$1; shift ;;
    esac
  done
  case $min in ''|*[!0-9]*) echo "stalls: --min takes whole minutes ($usage)" >&2; return 2 ;; esac
  [ -n "$self$team" ] || { echo "$usage" >&2; return 2; }

  local reg=
  if [ -n "$team" ]; then
    reg=$(_reg "$team")
    [ -f "$reg" ] || { printf 'no teammates recorded for %s\n' "$team" >&2; return 3; }
  fi
  local ps1; ps1=$(_sl_ps)
  [ -n "$ps1" ] || { echo "stalls: ps printed nothing" >&2; return 3; }
  local from=${TEAM_STALLS_FROM:-$$} roots="" skip
  skip=$(_sl_chain "$from" "$ps1")

  if [ -n "$self" ]; then
    local me; me=$(_sl_self "$from" "$ps1")
    [ -n "$me" ] || { echo "stalls: --self: not run from a Claude Code Bash tool shell (no shell-snapshots ancestor)" >&2; return 3; }
    roots+="${TEAM_MEMBER:-self}"$'\t'"$me"$'\n'
  fi
  if [ -n "$reg" ]; then
    local lay title st sid pids p
    while read -r _ _ lay title _ _ _ _ st sid _; do
      case $lay in pane|tab) ;; *) continue ;; esac
      [ "${st:-live}" != finished ] || continue
      if [ -z "${sid:-}" ] || [ "$sid" = - ]; then
        echo "stalls: $title has no recorded session id (spawned before rev5); not scanned" >&2; continue
      fi
      pids=$(awk -v s="$sid" '{ c = $0; sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]*/, "", c)
        if (index(c " ", "--session-id " s " ") || index(c " ", "--resume " s " ") \
            || index(c " ", "--session-id=" s " ") || index(c " ", "--resume=" s " ")) print $1 }' <<<"$ps1")
      [ -n "$pids" ] || { echo "stalls: $title: no claude process with session $sid here (exited, or on another host)" >&2; continue; }
      for p in $pids; do roots+="$title"$'\t'"$p"$'\n'; done
    done < "$reg"
  fi

  local cands; cands=$(_sl_candidates "$ps1" "$roots" "$((min * 60))" "$skip")
  # Deduplicate by shell+top: a wrapper and its claude both lead to the same shells.
  cands=$(awk -F'\t' '!seen[$2 FS $3]++' <<<"$cands")
  [ -n "$cands" ] || return 0

  sleep "${TEAM_STALLS_SAMPLE:-3}"
  local ps2 tops s1 s2 hits=0 label shell top leaf et cmd a b
  ps2=$(_sl_ps)
  tops=$(awk -F'\t' '{print $3}' <<<"$cands" | tr '\n' ' ')
  s1=$(_sl_sig "$ps1" "$tops"); s2=$(_sl_sig "$ps2" "$tops")
  while IFS=$'\t' read -r label shell top leaf et cmd; do
    a=$(awk -v t="$top" '$1==t {print $2, $3; exit}' <<<"$s1")
    b=$(awk -v t="$top" '$1==t {print $2, $3; exit}' <<<"$s2")
    # Stalled only when the subtree is still there, unchanged, and never running.
    [ "$a" = "$b" ] && [ "${a% *}" != gone ] && [ "${a##* }" = 0 ] || continue
    cmd=$(printf '%s' "$cmd" | tr '\t\n' '  ' | cut -c1-80)
    printf '%s\t%s\t%s\t%s\t%s\n' "$label" "$shell" "$leaf" "$(_sl_human "$et")" "$cmd"
    hits=$((hits + 1))
  done <<<"$cands"
  [ "$hits" -eq 0 ] || return 1
  return 0
}
