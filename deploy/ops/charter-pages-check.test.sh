#!/bin/bash
# Test for charter-pages-check.sh with stand-ins for docker and curl; alerts are only logged. It needs no network.
#   bash deploy/ops/charter-pages-check.test.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/state" "$T/home/log"
fails=0
# docker: what a file says of a container, in the order that the check asks for. No file: there is none.
cat > "$T/bin/docker" <<'S'
#!/bin/bash
[ "$1" = inspect ] || exit 9
cat "$T/${@: -1}.inspect" 2>/dev/null || { echo "Error: No such object" >&2; exit 1; }
S
# curl: the body in a file named after the address. No file: no answer.
cat > "$T/bin/curl" <<'S'
#!/bin/bash
url="${@: -1}"; cat "$T/$(tr '/:' '__' <<<"${url#http://}")" 2>/dev/null || exit 7
S
chmod +x "$T/bin/docker" "$T/bin/curl"; export T
run() { CHARTER_OPS_PATH="$T/bin:/usr/bin:/bin" CHARTER_OPS_ENV=/nonexistent CHARTER_PAGES_HOME="$T/home" CHARTER_OPS_STATE="$T/state" "$here/charter-pages-check.sh" "$@"; }
is() { echo "$2|$3|$1|$4|0|10.0.0.2" > "$T/charter-pages.inspect"; }   # is <id> <status> <health> <started>
says() { printf '%s' "$2" > "$T/10.0.0.$1_agents"; }
of() { cat "$T/state/$1.state" 2>/dev/null || echo none; }
# expect <exit> <text> <alert states of pages/pages-restart/pages-differs> <name>
expect() {
  out="$(run --alert 2>&1)"; rc=$?; st="$(of pages)/$(of pages-restart)/$(of pages-differs)"
  if [ "$rc" = "$1" ] && grep -qF "$2" <<<"$out" && [ "$st" = "$3" ]; then echo "PASS $4"; else echo "FAIL $4: exit $rc, $st: $out"; fails=1; fi
}
# sent <key> <DOWN count> <RECOVERED count>
sent() {
  local d r; d="$(grep -c "^[^ ]* $1 DOWN" "$T/state/alerts.log")"; r="$(grep -c "^[^ ]* $1 RECOVERED" "$T/state/alerts.log")"
  if [ "$d/$r" = "$2/$3" ]; then echo "PASS $1: $2 alerts, $3 all-clears"; else echo "FAIL $1: $d alerts and $r all-clears, not $2 and $3"; fails=1; fi
}
echo "running||door|x|0|10.0.0.3" > "$T/charter-door.inspect"
says 2_3702 page; says 3_3701 page

mv "$T/home" "$T/gone"; expect 0 'not installed' ok/ok/ok 'not installed: all is well'; mv "$T/gone" "$T/home"
expect 1 'there is no container charter-pages' fail/ok/ok 'the folder is there and the container is not: at once'
is a running healthy t1
expect 0 'charter-pages is healthy' ok/ok/ok 'healthy, and the same page'
expect 0 'the same /agents' ok/ok/ok 'and still'
sent pages 1 1; sent pages-restart 0 0; sent pages-differs 0 0

is a running unhealthy t1; expect 1 'is running and unhealthy' fail/ok/ok 'unhealthy: at once'
expect 1 'is running and unhealthy' fail/ok/ok 'and once only'
is a exited unhealthy t1; expect 1 'is exited' fail/ok/ok 'then stopped: the same alert'
sent pages 2 1
is a running healthy t1; expect 0 'is healthy' ok/ok/ok 'healthy again'; sent pages 2 2

is a running healthy t2; expect 1 'started again' ok/fail/ok 'the same container with another start: at once'
expect 0 'is healthy' ok/ok/ok 'no other since: over'; sent pages-restart 1 1
is a running starting t3; expect 1 'is running and starting' ok/fail/ok 'it started again, and is starting: that alone says nothing yet'
is a running starting t4; expect 1 'is running and starting' fail/fail/ok 'still starting at the next look'
is a running healthy t4; expect 0 'is healthy' ok/ok/ok 'all over'; sent pages 3 3; sent pages-restart 2 2
is b running healthy t5; expect 0 'is healthy' ok/ok/ok 'another container, as after a deploy, is no restart'

# A look by hand changes nothing: the next one still sees the restart.
is b running healthy t6; out="$(run)"; if [ $? = 1 ] && grep -q 'started again' <<<"$out" && [ "$(of pages-restart)" = ok ]; then echo 'PASS by hand it says so and alerts nothing'; else echo "FAIL by hand: $out"; fails=1; fi
expect 1 'started again' ok/fail/ok 'and the timer still alerts'
expect 0 'is healthy' ok/ok/ok 'over'

says 2_3702 old; expect 1 'another /agents than the door' ok/ok/ok 'another page, once: a deploy may be under way'
expect 1 'another /agents than the door' ok/ok/fail 'twice: alert'
says 2_3702 page; expect 0 'the same /agents' ok/ok/ok 'the same again'; sent pages-differs 1 1
rm "$T/10.0.0.2_3702_agents"; expect 1 'gives no /agents' ok/ok/ok 'healthy and no page, once'
expect 1 'gives no /agents' ok/ok/fail 'twice: alert'
# Without the door there is nothing to compare with. That is the canary's to say, and it does not end a fault.
rm "$T/10.0.0.3_3701_agents"; expect 0 'is healthy' ok/ok/fail 'the door gives none: nothing is said of the page'
says 2_3702 page; says 3_3701 page; expect 0 'the same /agents' ok/ok/ok 'both again'; sent pages-differs 2 2

# The three keys do not mute each other, and a stopped container is one fault, not two.
is b exited healthy t6; says 2_3702 old; expect 1 'is exited' fail/ok/ok 'stopped: nothing is asked of it'
expect 1 'is exited' fail/ok/ok 'and still'
rm "$T/charter-pages.inspect"; expect 1 'there is no container charter-pages' fail/ok/ok 'removed'
# No token in what it says, with a channel set up: the check gives the alert script the words only.
echo secret-token > "$T/token"; echo "TELEGRAM_BOT_TOKEN_FILE=$T/token" > "$T/env"
out="$(CHARTER_OPS_PATH="$T/bin:/usr/bin:/bin" CHARTER_OPS_ENV="$T/env" CHARTER_PAGES_HOME="$T/home" CHARTER_OPS_STATE="$T/state" "$here/charter-pages-check.sh" --alert 2>&1)"
if ! grep -rq secret-token "$T/state" <<<"$out" && ! grep -q secret-token <<<"$out"; then echo 'PASS no token is written'; else echo 'FAIL a token is written'; fails=1; fi
if [ "$fails" = 0 ]; then echo ok; else echo FAILED; exit 1; fi
