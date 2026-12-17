#!/usr/bin/env bash
# tests/team-stalls.sh — `team.sh stalls`: Bash tool calls blocked on an idle child (lib/stalls.sh).
# All headless: a stub `ps` on PATH prints a fixture process table (ps.1 on the first call, ps.2 on
# the second sample), a scratch TEAM_REG_DIR holds synthetic registries. Nothing reads real processes.
# USAGE:  bash tests/team-stalls.sh            (current worktree)
#         TEAM_SH=/path/to/team.sh bash tests/team-stalls.sh
# No -e: every case reports PASS/FAIL itself, so a failing command must not abort the run.
set -uo pipefail

TEAM_SH="${TEAM_SH:-$(cd "$(dirname "$0")/.." && pwd)/team.sh}"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fails=0; passes=0
pass() { echo "PASS  $1"; passes=$((passes+1)); }
fail() { echo "FAIL  $1${2:+ — $2}"; fails=$((fails+1)); }
unset TEAM_MEMBER TEAM_MODEL TEAM_STALLS_FROM
unset MACTERM_SESSION TEAM_BACKEND   # never reach the real arcaterm CLI (see tests/team-build.sh)

mkdir -p "$W/bin" "$W/ps"
export STUB_PS="$W/ps"
cat > "$W/bin/ps" <<'SH'
#!/usr/bin/env bash
# Fixture ps: the Nth call prints $STUB_PS/ps.N, or ps.1 when there is no such file.
n=$(( $(cat "$STUB_PS/count" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB_PS/count"
if [ -f "$STUB_PS/ps.$n" ]; then cat "$STUB_PS/ps.$n"; else cat "$STUB_PS/ps.1"; fi
SH
chmod +x "$W/bin/ps"
export PATH="$W/bin:$PATH"
export TEAM_REG_DIR="$W/reg"; mkdir -p "$TEAM_REG_DIR"
export TEAM_STALLS_SAMPLE=0

SNAP='/bin/zsh -c source /h/.claude/shell-snapshots/snapshot-zsh-1-ab.sh 2>/dev/null || true && eval'
# pid ppid etime time stat command (ps right-aligns the numbers: keep the leading spaces)
cat > "$STUB_PS/ps.1" <<EOF
    1     0 9-00:00:00   1:00.00 Ss   /sbin/launchd
  100     1   02:00:00   0:00.10 Ss   /bin/zsh -c cd /w && TEAM_MEMBER=st-idle claude --session-id sid-idle --name st-idle "goal"
  101   100   02:00:00   3:00.00 S+   claude --session-id sid-idle --name st-idle --model opus goal text
  102   101   01:48:20   0:00.01 Ss   $SNAP 'ls -la'
  103   102   01:48:12   0:00.00 S    eza -la
  200     1   01:00:00   1:00.00 S+   claude --resume sid-busy --name st-busy
  201   200      20:05   0:00.01 Ss   $SNAP 'python3 query.py'
  202   201      20:00   0:05.00 S    python3 query.py
  250     1   01:00:00   1:00.00 S+   claude --session-id sid-run --name st-run
  251   250      12:05   0:00.01 Ss   $SNAP 'gzip big'
  252   251      12:00   0:09.00 R    gzip big
  300     1   01:00:00   1:00.00 S+   claude --session-id sid-young --name st-young
  301   300      01:05   0:00.01 Ss   $SNAP 'cat'
  302   301      01:00   0:00.00 S    cat
  400     1   01:00:00   1:00.00 S+   claude --session-id sid-done --name st-done
  401   400      30:05   0:00.01 Ss   $SNAP 'git log'
  402   401      30:00   0:00.00 S    less
  500     1   01:00:00   1:00.00 S+   claude --session-id sid-sleep --name st-sleep
  501   500      09:05   0:00.01 Ss   $SNAP 'sleep 600'
  502   501      09:00   0:00.00 S    sleep 600
  700     1   01:00:00   1:00.00 S+   claude --session-id sid-pipe --name st-pipe
  701   700      10:05   0:00.01 Ss   $SNAP 'timeout 120 bash x.sh'
  702   701      10:00   0:00.00 S    timeout 120 bash x.sh
  703   702      10:00   0:00.00 S    bash x.sh
  704   703      09:59   0:00.00 S    less README.md
  800     1   01:00:00   1:00.00 S+   claude --session-id sid-exit --name st-exit
  801   800      15:05   0:00.01 Ss   $SNAP 'cat'
  802   801      15:00   0:00.00 S    cat
  900     1   05:00:00   9:00.00 S+   claude --name lead
  901   900      06:05   0:00.01 Ss   $SNAP 'sleep 300; bash team.sh stalls --self'
  902   901      06:00   0:00.00 S    bash team.sh stalls --self
  903   900 2-03:00:00   0:00.01 Ss   $SNAP 'cat <<EOF'
  904   903 2-03:00:00   0:00.00 S    cat
  905   900      04:05   0:00.01 Ss   $SNAP 'sleep 300'
  906   905      04:00   0:00.00 S    sleep 300
EOF
# Second sample: the query gained CPU time, the st-exit `cat` exited; everything else is unchanged.
sed -e 's/^\(  202 .*\)0:05\.00/\10:07.50/' -e '/^  802 /d' "$STUB_PS/ps.1" > "$STUB_PS/ps.2"

row() { echo "cmux surface:$1 pane $2 opus - $W/run /w ${4:-live} $3 /w"; }
{ row 1 st-idle sid-idle; row 2 st-busy sid-busy; row 3 st-run sid-run; row 4 st-young sid-young
  row 5 st-done sid-done finished; row 6 st-sleep sid-sleep; row 7 st-pipe sid-pipe; row 8 st-exit sid-exit
  row 9 st-gone sid-gone
  echo "cmux surface:10 pane st-old opus - $W/run /w"       # pre-rev5 row: no session id
  echo "cmux surface:11 dash st-monitor - - $W/run /w live - /w"; } > "$TEAM_REG_DIR/team-st.tabs"
{ row 2 ok-busy sid-busy; row 4 ok-young sid-young; } > "$TEAM_REG_DIR/team-ok.tabs"

# Run team.sh stalls with a fresh ps call count; sets out, err, rc.
run() { rm -f "$STUB_PS/count"; out=$(bash "$TEAM_SH" stalls "$@" 2>"$W/err"); rc=$?; err=$(cat "$W/err"); }
has() { grep -qF -- "$1" <<<"$out"; }
TAB=$'\t'

# ═══ T1 — team mode over the fixture ═══
run st
want_idle="st-idle${TAB}102${TAB}103${TAB}1h48m${TAB}eza -la"
[ "$(grep -c '^st-idle' <<<"$out")" = 1 ] && has "$want_idle" \
  && pass "S1: an idle child running >= 5 min is reported once (the wrapper shell carrying the session id adds no duplicate)" \
  || fail "S1: idle child" "out=[$out]"
! grep -q '^st-busy' <<<"$out" \
  && pass "S2: a child whose CPU time advances between samples is not reported" || fail "S2: busy child reported" "out=[$out]"
! grep -q '^st-run' <<<"$out" \
  && pass "S3: a child in state R is not reported even with unchanged CPU time" || fail "S3: running child reported" "out=[$out]"
! grep -q '^st-young' <<<"$out" \
  && pass "S4: a child younger than --min is not reported" || fail "S4: young child reported" "out=[$out]"
! grep -q '^st-sleep' <<<"$out" \
  && pass "S5: a deliberate sleep is not reported" || fail "S5: sleep reported" "out=[$out]"
! grep -q '^st-done' <<<"$out" \
  && pass "S6: a finished teammate's row is not scanned" || fail "S6: finished row scanned" "out=[$out]"
has "st-pipe${TAB}701${TAB}704${TAB}9m${TAB}less README.md" \
  && pass "S7: under a wrapper chain (timeout, bash) the leaf idle process is reported" \
  || fail "S7: leaf of chain" "out=[$out]"
! grep -q '^st-exit' <<<"$out" \
  && pass "S8: a child that exits between the two samples is not reported" || fail "S8: exited child reported" "out=[$out]"
[ "$(grep -c . <<<"$out")" = 2 ] && [ "$rc" = 1 ] \
  && pass "S9: exactly the two hits are printed and the exit is 1" || fail "S9: hit count / exit" "rc=$rc out=[$out]"
grep -q 'st-gone: no claude process' <<<"$err" && grep -q 'st-old has no recorded session id' <<<"$err" \
  && ! grep -q 'monitor' <<<"$out$err" \
  && pass "S10: a teammate with no process or no session id is noted on stderr; the monitor row is skipped" \
  || fail "S10: stderr notes" "err=[$err]"

run --min 0 st
has "st-young${TAB}301${TAB}302${TAB}1m${TAB}cat" \
  && pass "S11: --min 0 reports the young idle child, so --min is what excluded it" || fail "S11: --min 0" "out=[$out]"

run ok
[ "$rc" = 0 ] && [ -z "$out" ] \
  && pass "S12: nothing stalled: exit 0, no output" || fail "S12: clean team" "rc=$rc out=[$out]"

run nosuch
[ "$rc" = 3 ] && grep -q 'no teammates recorded for nosuch' <<<"$err" \
  && pass "S13: no registry: exit 3" || fail "S13: no registry" "rc=$rc err=[$err]"

# ═══ T2 — --self ═══
TEAM_STALLS_FROM=902 run --self
[ "$rc" = 1 ] && [ "$out" = "self${TAB}903${TAB}904${TAB}51h00m${TAB}cat" ] \
  && pass "S14: --self scans the caller's claude: the idle cat is reported, the caller's own shell and the sleeps are not" \
  || fail "S14: --self" "rc=$rc out=[$out]"
TEAM_MEMBER=st-lead TEAM_STALLS_FROM=902 run --self
grep -q "^st-lead${TAB}903" <<<"$out" \
  && pass "S15: --self labels hits with TEAM_MEMBER when set" || fail "S15: TEAM_MEMBER label" "out=[$out]"
TEAM_STALLS_FROM=902 run --self ok
[ "$rc" = 1 ] && [ "$out" = "self${TAB}903${TAB}904${TAB}51h00m${TAB}cat" ] \
  && pass "S16: --self with a team scans both (the team adds nothing stalled here)" || fail "S16: --self + team" "rc=$rc out=[$out]"
TEAM_STALLS_FROM=1 run --self
[ "$rc" = 3 ] && grep -q 'not run from a Claude Code Bash tool shell' <<<"$err" \
  && pass "S17: --self outside a Bash tool shell: exit 3" || fail "S17: --self outside" "rc=$rc err=[$err]"

# ═══ T3 — usage ═══
run;            r1=$rc
run --min x st; r2=$rc
run --bogus st; r3=$rc
run a b;        r4=$rc
[ "$r1$r2$r3$r4" = 2222 ] && pass "S18: no target, a bad --min, an unknown flag or two teams: exit 2" \
  || fail "S18: usage" "rc=$r1/$r2/$r3/$r4"

echo; echo "team-stalls: $passes passed, $fails failed"
[ "$fails" = 0 ] || exit 1
echo "all passed ($passes cases)"
