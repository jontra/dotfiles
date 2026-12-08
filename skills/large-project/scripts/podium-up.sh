#!/usr/bin/env bash
# Usage: podium-up.sh <project-dir> <short-name> [--ref <ref>] [--tilt <resources>] [--on-demand]
#                     [--login-wait <seconds>]
# Creates a Podium workspace "lp-<slug>-<short-name>" from home and joins it to the project. Podium
# and the dotfiles set up the rest on boot (credentials, Claude, Codex, Herdr, skills); this adds
# only what the project needs: the workspace registered in home's Herdr under that label, home
# registered there as "lp-home" (so its agents can message the leads), a 24h keepalive, the ledger
# and this skill pushed to ~/lp, and the laptop command Yoni runs to watch it (yoni.md and a
# notification). Without --tilt the PDE stays off (implementor Podiums); with it Tilt starts those
# resources (test Podiums). Spot capacity (the Podium template default) unless --on-demand, which is
# only for work Yoni asks to keep off Spot. --spot is still accepted and does nothing.
#
# Idempotent: when the workspace exists it is not created again, and every later step is repeated
# safely. A new Podium has no Cloudflare Access sign-in, which it needs to reach home: the script
# starts the sign-in there, hands Yoni its URL (yoni.md and a notification), and waits up to
# --login-wait seconds (default 600) for him to approve it.
#
# Prints label=, workspace=, target=, watch= and lp-home= (registered | missing) lines. Exit 0 when
# the Podium is fully joined; exit 3 when it is up but lp-home is missing: the next= line says what
# to do, then run the same command again.
set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPTS/lib.sh"

[ $# -ge 2 ] || die "usage: podium-up.sh <project-dir> <short-name> [--ref <ref>] [--tilt <resources>] [--on-demand] [--login-wait <seconds>]"
PROJECT_DIR="$(cd "$1" && pwd)"; SHORT="$2"; shift 2
REF=main; TILT=""; CAPACITY=spot; LOGIN_WAIT=600
while [ $# -gt 0 ]; do
  case "$1" in
    --ref) REF="${2:?}"; shift 2 ;;
    --tilt) TILT="${2:?}"; shift 2 ;;
    --on-demand) CAPACITY=on-demand; shift ;;
    --spot) shift ;;  # the default; kept so older callers still work
    --login-wait) LOGIN_WAIT="${2:?}"; shift 2 ;;
    *) die "unknown option $1" ;;
  esac
done
[[ "$SHORT" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "short name must be lowercase letters, digits and '-'"
SLUG="$(project_slug "$PROJECT_DIR")"
WS="lp-$SLUG-$SHORT"
# The Podium gateway's Cloudflare Access app (prod-il).
ACCESS_APP="${LP_ACCESS_APP:-https://podium.int.act.security}"
log() { printf '> %s\n' "$*" >&2; }
tell_yoni() { # <title> <line>: append to yoni.md and raise a notification on home
  printf -- '- %s podium-up.sh: %s\n' "$(date '+%Y-%m-%d %H:%M')" "$2" >>"$PROJECT_DIR/yoni.md"
  herdr notification show "$SLUG: $1" --body "$2" --sound request >/dev/null 2>&1 </dev/null || true
}

# Home needs its own sign-in before anything is created, or a later step fails half-way.
if ! out="$(dx_run ws list -o json 2>&1 >/dev/null </dev/null)"; then
  printf '%s\n' "$out" >&2
  die "dx cannot reach Podium from home. If it is the Cloudflare Access sign-in, run on home:
  cloudflared access login --quiet $ACCESS_APP
give Yoni the URL it prints, and run this again once he approves."
fi

full_name() {
  dx_run ws list -o json </dev/null | python3 -c '
import json, sys
ws = sys.argv[1]
for w in json.load(sys.stdin).get("items", []):
    if w["name"] == ws or w["name"].endswith("-" + ws): print(w["name"], w.get("phase") or ""); break' "$WS"
}

read -r FULL PHASE < <(full_name) || true
if [ -z "${FULL:-}" ]; then
  if [ -n "$TILT" ]; then TILT_ARGS=(--tilt "$TILT"); else TILT_ARGS=(--no-autostart); fi
  log "creating $WS (ref $REF, $CAPACITY)"
  dx_run ws create "$WS" --ref "$REF" --capacity "$CAPACITY" "${TILT_ARGS[@]}" --wait </dev/null >&2
  read -r FULL PHASE < <(full_name) || true
  [ -n "${FULL:-}" ] || die "workspace $WS not found after create"
else
  log "$FULL exists ($PHASE); not creating it again"
  case "$PHASE" in
    Stopped|Paused) dx_run ws start "$FULL" </dev/null >&2 ;;
  esac
fi
for step in Dotfiles "Agent skills"; do
  dx_run ws wait "$FULL" --step "$step" --timeout 1200 </dev/null >&2
done
dx_run ws ssh "$FULL" -- true </dev/null >/dev/null
TARGET="$(ws_alias "$FULL")"
rssh() { ssh -n -o ConnectTimeout=20 "$TARGET" "$@"; }

# dx ws create saves the workspace in Herdr itself, labelled "<env>/<name>"; the project calls it $WS.
log "herdr: register $WS here"
read -r MID MLABEL < <(herdr machine list </dev/null | awk -F'\t' -v t="$TARGET" '$3 == t { print $1, $2; exit }') || true
if [ -z "${MID:-}" ]; then
  herdr machine add "$TARGET" --label "$WS" --remote-session main </dev/null >&2
elif [ "$MLABEL" != "$WS" ]; then
  herdr machine rename "$MID" --label "$WS" </dev/null >&2
fi

dx_run ws keepalive "$FULL" --for 24h </dev/null >/dev/null 2>&1 ||
  log "keepalive refused (in quiet hours only work in the workspace keeps it up); set it later: dx ws keepalive $FULL --for 24h"
"$SCRIPTS/sync.sh" "$PROJECT_DIR" push --machine "$WS" </dev/null >/dev/null

WATCH="dx ws link $FULL && ovis-connect $TARGET"
# Yoni watches from the laptop's Herdr and Ovis, which no Podium can reach: hand him the command once.
grep -qF "new Podium $WS;" "$PROJECT_DIR/yoni.md" 2>/dev/null ||
  tell_yoni "new Podium $WS" "new Podium $WS; to watch it, on the laptop: \`$WATCH\`"

# Commands run on the new Podium, from its checkout with mise active; herdr is whichever is on PATH
# (/usr/local/bin on a fresh Podium).
REMOTE_ENV='cd /workspace/act && eval "$(mise activate bash)" >/dev/null 2>&1; H=$(command -v herdr || echo ~/.local/bin/herdr)'
HOME_STATE=missing; NEXT=""
HOME_WS="$(home_workspace </dev/null)"
# Reaching home needs the sign-in (dx ws list works without one); this also writes the ssh alias.
remote_signed_in() { rssh "$REMOTE_ENV; timeout 90 dx ws ssh '$HOME_WS' -- true </dev/null >/dev/null 2>&1"; }
if [ -z "$HOME_WS" ]; then
  NEXT="home is not a Podium; agents on $WS reach the leads through the ledger only"
else
  if ! remote_signed_in; then
    log "$WS has no Cloudflare Access sign-in; starting one there"
    URL="$(rssh "$REMOTE_ENV; mkdir -p ~/lp; nohup cloudflared access login --quiet '$ACCESS_APP' >~/lp/access-login.log 2>&1 </dev/null & sleep 8; cat ~/lp/access-login.log" 2>&1 |
      grep -Eo 'https://[^ ]+' | grep -v "^$ACCESS_APP/*\$" | head -1 || true)"
    if [ -n "$URL" ]; then
      tell_yoni "approve Podium sign-in for $WS" "$WS needs a Cloudflare Access sign-in so its agents can reach home: open $URL and approve"
      log "waiting up to ${LOGIN_WAIT}s for Yoni to approve $URL"
      deadline=$(( $(date +%s) + LOGIN_WAIT ))
      until remote_signed_in || [ "$(date +%s)" -ge "$deadline" ]; do sleep 15; done
    fi
  fi
  if remote_signed_in; then
    log "herdr: register home ($HOME_WS) on $WS as $HOME_LABEL"
    if rssh "$REMOTE_ENV &&
        dx ws ssh '$HOME_WS' -- true </dev/null >/dev/null &&
        a=\$(grep -h -E '^Host podium\\.[a-z0-9-]+\\.$HOME_WS\$' ~/.ssh/config.d/*.conf | awk '{ print \$2; exit }') &&
        [ -n \"\$a\" ] &&
        { \$H machine list </dev/null | awk -F'\t' '{ print \$2 }' | grep -qx '$HOME_LABEL' ||
          \$H machine add \"\$a\" --label '$HOME_LABEL' --remote-session main </dev/null; }" >&2; then
      HOME_STATE=registered
    else
      NEXT="registering home on $WS failed (see the output above); fix it, then run this command again"
    fi
  else
    NEXT="$WS has no Cloudflare Access sign-in: on $WS run \`cloudflared access login --quiet $ACCESS_APP\`, have Yoni approve the URL it prints, then run this command again"
  fi
fi

echo "label=$WS"
echo "workspace=$FULL"
echo "target=$TARGET"
echo "watch=$WATCH"
echo "lp-home=$HOME_STATE"
if [ "$HOME_STATE" != registered ]; then
  echo "next=$NEXT"
  [ -z "$HOME_WS" ] && exit 0
  exit 3
fi
