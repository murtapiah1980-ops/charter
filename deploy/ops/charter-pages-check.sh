#!/bin/bash
# charter-pages-check: is charter-pages, the website in Rattle, up, has it started again, and does it give the door's pages?
#
#   charter-pages-check.sh [--alert]
#
# Run by charter-ops-check.sh every 5 minutes. Visitors get their pages from the door while charter-pages does not answer (deploy/door/Caddy.snippet), so nobody
# else would notice. Three kinds of trouble, each with its own alert key, so one never mutes the other and each recovers on its own:
#   pages          the container is not there, does not run, or is unhealthy: at once. Still starting: on the second look in a row.
#   pages-restart  the same container has started again since the last look: a crash, too much memory, a restart of the machine, or somebody. Over at the
#                  next look without one. A container made anew, as by a deploy, is none.
#   pages-differs  /agents has other bytes than at the door, or does not come though the container is healthy. On the second look in a row, as both are not
#                  deployed at one moment. If the door gives none there is nothing to compare with, and nothing is said.
# While there is no folder CHARTER_PAGES_HOME (/root/charter-pages) it is not installed, and all is well.
# --alert sends each key through charter-alert.sh and keeps the last start in $CHARTER_OPS_STATE/pages.seen. Without it nothing is changed.
# What to do: docs/ops.md, "The pages in Rattle".
set -uo pipefail
export PATH="${CHARTER_OPS_PATH:-/usr/local/bin:/usr/bin:/bin}"
ENV_FILE="${CHARTER_OPS_ENV:-/etc/charter-ops/env}"
if [ -r "$ENV_FILE" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    k="${line%%=*}"; v="${line#*=}"
    [ -z "${!k+x}" ] && export "$k=$v"
  done < "$ENV_FILE"
fi
STATE="${CHARTER_OPS_STATE:-/var/lib/charter-ops}"
SEEN="$STATE/pages.seen"
NETWORK=relay_deploy_net
MEANWHILE='Visitors get the pages from the door meanwhile. docs/ops.md, "The pages in Rattle"'
here="$(cd "$(dirname "$0")" && pwd)"
alert=0; [ "${1:-}" = "--alert" ] && alert=1
bad=0

# report <key> <title> ok <message>, or report <key> <title> <fails in a row before an alert> <message>
report() {
  if [ "$3" = ok ]; then
    echo "ok: $4"
    [ "$alert" = 1 ] && "$here/charter-alert.sh" "$1" ok "$2" "$4"
  else
    echo "FAIL: $4"
    [ "$alert" = 1 ] && FAIL_AFTER="$3" "$here/charter-alert.sh" "$1" fail "$2" "$4"
    bad=1
  fi
  return 0
}
up() { report pages 'Charter pages: the container' "$@"; }
restart() { report pages-restart 'Charter pages: started again' "$@"; }
differs() { report pages-differs 'Charter pages: not the pages of the door' "$@"; }
look() {
  docker inspect -f '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}|{{.Id}}|{{.State.StartedAt}}|{{.RestartCount}}|{{with index .NetworkSettings.Networks "'"$NETWORK"'"}}{{.IPAddress}}{{end}}' "$1" 2>/dev/null
}
# A sum of the bytes of /agents. It fails if they do not come, or not with 200.
page() { curl -fsS -m 5 "http://$1/agents" 2>/dev/null | cksum; }

if [ ! -d "${CHARTER_PAGES_HOME:-/root/charter-pages}" ]; then
  for it in up restart differs; do $it ok 'charter-pages is not installed here'; done
  exit 0
fi
if ! it="$(look charter-pages)"; then
  up 1 "there is no container charter-pages, or Docker does not answer. $MEANWHILE"
  exit 1
fi
IFS='|' read -r status health id started restarts address <<<"$it"

if [ "$status $health" = 'running healthy' ]; then up ok 'charter-pages is healthy'
elif [ "$status" = running ]; then
  after=1; [ "$health" = starting ] && after=2
  up "$after" "charter-pages is running and ${health:-has no health check}. $MEANWHILE"
else up 1 "charter-pages is $status. $MEANWHILE"; fi

read -r seenId seenStart < <(cat "$SEEN" 2>/dev/null)
if [ "${seenId:-}" = "$id" ] && [ "$seenStart" != "$started" ]; then
  restart 1 "charter-pages has started again, at $started ($restarts times by Docker itself). Why: docker logs charter-pages, and dmesg for its memory. $MEANWHILE"
else restart ok 'charter-pages has not started again since the last look'; fi
[ "$alert" = 1 ] && mkdir -p "$STATE" && echo "$id $started" > "$SEEN"

if [ "$status $health" = 'running healthy' ]; then
  IFS='|' read -r _ _ _ _ _ door < <(look charter-door)
  if [ -n "${door:-}" ] && theirs="$(page "$door:3701")"; then
    if ! ours="$(page "$address:3702")"; then differs 2 "charter-pages is healthy and gives no /agents. $MEANWHILE"
    elif [ "$ours" != "$theirs" ]; then differs 2 'charter-pages gives another /agents than the door: were both built from the same tree? docs/ops.md, "The pages in Rattle"'
    else differs ok 'charter-pages gives the same /agents as the door'; fi
  fi
fi
exit "$bad"
